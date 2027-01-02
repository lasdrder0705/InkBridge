// InkBridge 开源与教学插件社区目录（声明式 v1 / v2 安全清单，零远端代码执行）。
import { BROWSER_USE_PLUGIN_ID, browserUseManifest } from './browser-use.js';
import toolbox from './toolbox.json' with { type: 'json' };
import quick from './quick.json' with { type: 'json' };
import { classroomChecks } from './checks.js';

export const COMMUNITY_CATEGORIES = Object.freeze([
  '全部',
  '浏览器自动化',
  '教学审计',
  '可视化图表',
  '数理学科',
  '文档排版',
  '开发工具',
  '工作流效率'
]);

export function buildCommunityCatalog({ autoCompactManifest }) {
  const checkMap = new Map(classroomChecks.map(c => [c.id, c]));
  const makeCheckManifest = (id) => {
    const c = checkMap.get(id);
    return {
      name: c.id,
      version: '1.0.0',
      description: c.description,
      dshGo: {
        v: 1,
        title: c.title,
        contributes: {
          'composer.actions': [{ id: 'audit', label: c.title, effect: { type: 'insert', text: c.prompt } }]
        }
      }
    };
  };

  return Object.freeze([
    {
      id: BROWSER_USE_PLUGIN_ID,
      title: 'Browser-Use 浏览器操控',
      category: '浏览器自动化',
      author: 'InkBridge / browser-use',
      version: '1.0.0',
      description: '默认启用的交互式浏览器操控插件：DOM 元素编号蒸馏、点击填写、滚动提取与截图复核，支持公开网页与本地/工程文件。',
      tags: ['browser-use', '浏览器', '自动化', '抓取', 'dom', '截图'],
      builtin: true,
      defaultEnabled: true,
      capabilities: ['browserUse', 'actions', 'slashCommands', 'skills'],
      sourceUrl: 'https://github.com/browser-use/browser-use',
      manifest: browserUseManifest
    },
    {
      id: autoCompactManifest.name,
      title: '自动上下文压缩',
      category: '工作流效率',
      author: 'InkBridge Core',
      version: autoCompactManifest.version,
      description: autoCompactManifest.description,
      tags: ['compact', '上下文', '压缩', '缓存', 'token'],
      builtin: true,
      defaultEnabled: true,
      capabilities: ['actions', 'compact'],
      sourceUrl: 'https://github.com/ccch1mneyyy/dsh-Go',
      manifest: autoCompactManifest
    },
    {
      id: 'inkbridge-visual-audit',
      title: '视觉、公式与全交互态巡检',
      category: '教学审计',
      author: 'InkBridge QA',
      version: '1.0.0',
      description: checkMap.get('inkbridge-visual-audit').description,
      tags: ['审计', '公式', '重叠', '热区', '巡检', 'qa'],
      builtin: true,
      defaultEnabled: true,
      capabilities: ['actions', 'checks'],
      sourceUrl: 'https://github.com/ccch1mneyyy/dsh-Go',
      manifest: makeCheckManifest('inkbridge-visual-audit')
    },
    {
      id: 'inkbridge-projection',
      title: 'iPad 排版检查',
      category: '教学审计',
      author: 'InkBridge QA',
      version: '1.0.0',
      description: checkMap.get('inkbridge-projection').description,
      tags: ['ipad', '排版', '越界', '截断', '投影'],
      builtin: true,
      defaultEnabled: true,
      capabilities: ['actions', 'checks'],
      sourceUrl: 'https://github.com/ccch1mneyyy/dsh-Go',
      manifest: makeCheckManifest('inkbridge-projection')
    },
    {
      id: 'inkbridge-interaction',
      title: '交互控件热区审计',
      category: '教学审计',
      author: 'InkBridge QA',
      version: '1.0.0',
      description: checkMap.get('inkbridge-interaction').description,
      tags: ['交互', '热区', '触控', '按钮', '遮挡'],
      builtin: true,
      defaultEnabled: true,
      capabilities: ['actions', 'checks'],
      sourceUrl: 'https://github.com/ccch1mneyyy/dsh-Go',
      manifest: makeCheckManifest('inkbridge-interaction')
    },
    {
      id: toolbox.name,
      title: 'DSH Go 工具箱',
      category: '开发工具',
      author: 'DSH-TUI',
      version: toolbox.version,
      description: '代码评审、交互回归检查清单与输入框字数统计。',
      tags: ['review', '评审', '工具箱', 'dsh-go'],
      builtin: true,
      defaultEnabled: true,
      capabilities: ['actions'],
      sourceUrl: 'https://github.com/ccch1mneyyy/dsh-Go',
      manifest: toolbox
    },
    {
      id: quick.name,
      title: '快捷总结助手',
      category: '工作流效率',
      author: 'DSH-TUI',
      version: quick.version,
      description: '一键插入结构化对话总结提示词，快速沉淀阶段性进展。',
      tags: ['总结', '提示词', '摘要', 'dsh-go'],
      builtin: true,
      defaultEnabled: true,
      capabilities: ['actions'],
      sourceUrl: 'https://github.com/ccch1mneyyy/dsh-Go',
      manifest: quick
    },
    {
      id: 'inkbridge-mermaid-diagrams',
      title: 'Mermaid 流程图与架构图',
      category: '可视化图表',
      author: 'Mermaid Community',
      version: '1.1.0',
      description: '在课件与讲义中绘制高清晰度流程图、时序图、状态机与类图，自动适配纸墨浅深主题与点击高亮路径。',
      tags: ['mermaid', '流程图', '时序图', '状态图', '架构', 'svg'],
      builtin: false,
      defaultEnabled: false,
      capabilities: ['actions', 'slashCommands', 'skills', 'packages'],
      sourceUrl: 'https://github.com/mermaid-js/mermaid',
      manifest: {
        name: 'inkbridge-mermaid-diagrams',
        version: '1.1.0',
        description: '绘制高清晰度流程图、时序图、状态机与概念关系图，适配纸墨风格与交互高亮。',
        dshGo: {
          v: 2,
          title: { zh: 'Mermaid 流程图与架构图', en: 'Mermaid Diagrams' },
          actions: [
            {
              id: 'flowchart',
              label: '插入交互流程图',
              effect: { type: 'insert', text: '请为当前知识点绘制可点击节点联动解释的 SVG/Mermaid 流程图，保持纸墨高对比度、无节点重叠。' }
            },
            {
              id: 'sequence',
              label: '插入时序图',
              effect: { type: 'insert', text: '请绘制带步骤高亮的时序图，逐步展示各模块间的消息流转。' }
            }
          ],
          slashCommands: [
            {
              name: 'mermaid',
              label: '绘制流程图/时序图',
              description: '快速插入结构清晰、节点可交互解释的 Mermaid/SVG 图示',
              hint: '描述节点与流程关系',
              effect: { type: 'insert', text: '请根据以下流程生成清晰的纸墨风交互流程图（无标签重叠）：' }
            }
          ],
          skills: [
            {
              id: 'mermaid-svg-craft',
              title: 'Mermaid 流程图排版规范',
              description: '离线兼容的流程图/时序图/状态机 SVG 绘制与节点交互规范',
              body: '在离线单文件 HTML 课件中绘制流程图、时序图或状态图时，优先采用语义清晰的矢量 SVG 分层绘制（支持点击节点高亮上下游与显示说明），避免依赖外部网络加载；节点文案简洁不换行溢出，箭头避让文本留足 ≥12px 边距，严禁使用 emoji。'
            }
          ],
          packages: [
            { name: 'mermaid', version: '11.x', globalName: 'mermaid', note: '离线课件优先纯 SVG 实现以保证零外链可打开' }
          ]
        }
      }
    },
    {
      id: 'inkbridge-chartjs-studio',
      title: 'Chart.js 统计图表工坊',
      category: '可视化图表',
      author: 'Chart.js Community',
      version: '1.0.0',
      description: '构建柱状图、折线图、散点回归与雷达对比图表，支持参数滑块实时重绘与悬停数值读数。',
      tags: ['chartjs', '图表', '统计', '数据可视化', '回归', 'canvas'],
      builtin: false,
      defaultEnabled: false,
      capabilities: ['actions', 'slashCommands', 'skills', 'packages'],
      sourceUrl: 'https://github.com/chartjs/Chart.js',
      manifest: {
        name: 'inkbridge-chartjs-studio',
        version: '1.0.0',
        description: '构建交互式柱状图、折线图、散点拟合与概率分布图表，支持滑块参数实时联动。',
        dshGo: {
          v: 2,
          title: { zh: 'Chart.js 统计图表工坊', en: 'Chart.js Studio' },
          actions: [
            {
              id: 'chart-interactive',
              label: '生成交互统计图',
              effect: { type: 'insert', text: '请用 Canvas/SVG 构建高信息密度交互统计图，配套参数滑块、动态均值/方差读数与悬停数据提示。' }
            }
          ],
          slashCommands: [
            {
              name: 'chart',
              label: '生成数据图表',
              description: '创建支持参数联动与悬停提示的教学统计图表',
              hint: '描述数据集或统计分布',
              effect: { type: 'insert', text: '请构建可交互教学统计图表，包含清晰坐标轴、图例与参数调节：' }
            }
          ],
          skills: [
            {
              id: 'chartjs-interactive',
              title: '交互统计图表设计准则',
              description: '高 DPI Canvas/SVG 统计图与数据探索交互规范',
              body: '绘制统计图表时适配 devicePixelRatio 保证 Retina/iPad 清晰度；采用克制的纸墨配色（主色不超过 3 种）；坐标刻度与图例不重叠；提供悬停/触控读数与参数滑块实时重绘；离线优先使用原生 Canvas2D 或 SVG 避免外链失败。'
            }
          ],
          packages: [
            { name: 'chart.js', version: '4.x', globalName: 'Chart', note: '离线单页可使用原生高 DPI Canvas/SVG 等效实现' }
          ]
        }
      }
    },
    {
      id: 'inkbridge-jsxgraph-geometry',
      title: 'JSXGraph 动态几何作图',
      category: '数理学科',
      author: 'JSXGraph Community',
      version: '1.0.0',
      description: '面向平面几何与解析几何的动态作图插件：支持拖拽顶点、尺规作图、辅助线、轨迹动画与角度/长度实时测算。',
      tags: ['jsxgraph', '几何', '动点', '尺规', '圆锥曲线', 'svg', '数学'],
      builtin: false,
      defaultEnabled: false,
      capabilities: ['actions', 'slashCommands', 'skills', 'packages'],
      sourceUrl: 'https://github.com/jsxgraph/jsxgraph',
      manifest: {
        name: 'inkbridge-jsxgraph-geometry',
        version: '1.0.0',
        description: '交互式平面几何与解析几何画板：支持拖拽动点、圆锥曲线、轨迹与实时度量。',
        dshGo: {
          v: 2,
          title: { zh: 'JSXGraph 动态几何作图', en: 'JSXGraph Geometry' },
          actions: [
            {
              id: 'dynamic-geo',
              label: '创建动态几何画板',
              effect: { type: 'insert', text: '请创建一个支持触控拖拽动点的动态几何画板，实时更新辅助线、角度弧标、线段长度与结论公式（严格上下分式排版）。' }
            }
          ],
          slashCommands: [
            {
              name: 'geometry',
              label: '动态几何画板',
              description: '构建可拖拽顶点、显示轨迹与实时测算的几何课件',
              hint: '输入几何图形或定理',
              effect: { type: 'insert', text: '请构建可拖拽动点的动态几何交互画板：' }
            }
          ],
          skills: [
            {
              id: 'jsxgraph-dynamic-geometry',
              title: '动态几何交互规范',
              description: '触控友好的动态平面几何与解析几何交互画板规范',
              body: '几何动点热区半径 ≥22px（视觉点 6px + 透明命中圈）适配 iPad 触控与 Apple Pencil；使用 Pointer Events 并 setPointerCapture 防止拖动丢失；所有顶点字母沿外角平分线偏移避让线段，角度弧标平滑贴合两条真实射线，公式严禁原始 ASCII。'
            }
          ],
          packages: [
            { name: 'jsxgraph', version: '1.x', globalName: 'JXG', note: '离线课件可直接用 SVG + Pointer Events 构造零依赖动态几何引擎' }
          ]
        }
      }
    },
    {
      id: 'inkbridge-function-plot-pro',
      title: '函数绘图增强（导数与积分）',
      category: '数理学科',
      author: 'InkBridge Math',
      version: '1.0.0',
      description: '深度调用内置离线 function-plot 与 KaTeX，提供多函数对比、动点切线、黎曼和定积分阴影与零点极值标注。',
      tags: ['function-plot', '函数', '微积分', '导数', '积分', 'katex', '数学'],
      builtin: false,
      defaultEnabled: false,
      capabilities: ['actions', 'slashCommands', 'skills', 'packages'],
      sourceUrl: 'https://github.com/mauriciopoppe/function-plot',
      manifest: {
        name: 'inkbridge-function-plot-pro',
        version: '1.0.0',
        description: '多函数图像对比、动态切线斜率、定积分黎曼和阴影与极值零点自动标注。',
        dshGo: {
          v: 2,
          title: { zh: '函数绘图增强', en: 'Function Plot Pro' },
          actions: [
            {
              id: 'plot-calculus',
              label: '绘制导数/积分交互图',
              effect: { type: 'insert', text: '请使用内置离线 function-plot 与 KaTeX 构建函数图像实验室，支持参数滑块、动点切线、积分区间阴影与零点/极值标注。' }
            }
          ],
          slashCommands: [
            {
              name: 'plot',
              label: '函数图像实验室',
              description: '绘制带切线、积分阴影和参数滑块的函数图像',
              hint: '输入函数表达式如 f(x)=sin(x)',
              effect: { type: 'insert', text: '请绘制带参数调节与动点切线的函数图像交互实验：' }
            }
          ],
          skills: [
            {
              id: 'function-plot-calculus',
              title: '函数与微积分可视化规范',
              description: '利用内置离线 function-plot / SVG 渲染函数图像与微积分交互',
              body: '坐标系保持网格克制、比例清晰，曲线与坐标标签严禁重叠；提供 x0 拖动滑块实时显示 f(x0)、切线方程与斜率；积分演示支持切换矩形/梯形分割数 n 并用上下分式或 KaTeX 显示精确解析值与数值逼近误差。'
            }
          ],
          packages: [
            { name: 'function-plot', version: 'builtin', globalName: 'functionPlot', note: '已离线内置于墨页课件运行时' }
          ]
        }
      }
    },
    {
      id: 'inkbridge-web-quiz-extractor',
      title: '网页题库提取助手',
      category: '浏览器自动化',
      author: 'InkBridge Edu',
      version: '1.0.0',
      description: '配合 Browser-Use 从公开教研网页或本地 HTML/Markdown 题单中提取题干、选项、答案与解析，生成离线交互刷题课件。',
      tags: ['题库', '刷题', '提取', 'browser-use', '教研', 'quiz'],
      builtin: false,
      defaultEnabled: false,
      capabilities: ['actions', 'slashCommands', 'skills', 'browserUse'],
      sourceUrl: 'https://github.com/browser-use/browser-use',
      manifest: {
        name: 'inkbridge-web-quiz-extractor',
        version: '1.0.0',
        description: '配合 Browser-Use 提取网页题目与解析，转为纸墨风离线刷题单页课件。',
        dshGo: {
          v: 2,
          title: { zh: '网页题库提取助手', en: 'Web Quiz Extractor' },
          actions: [
            {
              id: 'extract-quiz',
              label: '提取当前页为刷题课件',
              effect: { type: 'insert', text: '/browser-use 请提取当前浏览器页面中的所有题目、选项、答案与解析，并制作为纸墨风离线刷题互动课件（公式严格上下分式排版）。' }
            }
          ],
          slashCommands: [
            {
              name: 'extract-quiz',
              label: '网页转离线刷题页',
              description: '抓取当前浏览器页题目并生成互动刷题课件',
              hint: '可选指定题号或筛选条件',
              effect: { type: 'insert', text: '/browser-use 从当前页面提取题目与解析，构建支持错题本与即时判分的离线刷题课件：' }
            }
          ],
          skills: [
            {
              id: 'web-quiz-extraction',
              title: '题库抽取与离线刷题构建规范',
              description: '从网页抽取题目并构建低堆叠纸墨风交互刷题页',
              body: '先通过 browser_use 的 snapshot/extract 获取完整题干、选项与解析（长页需分步 scroll 确认无遗漏）；再生成单页离线刷题应用，具备逐题作答、解析展开、错题筛选与进度记录；全部数学公式严格渲染为标准上下分式与上下标，严禁原始 ASCII 数学符号。'
            }
          ],
          browserUse: {
            allowedActions: ['snapshot', 'scroll', 'extract', 'click'],
            extractHint: '识别题号、题干、A/B/C/D 选项、参考答案与解析段落。',
            presets: [
              {
                id: 'quiz-extract-pass',
                label: '抓取当前页题库',
                description: '蒸馏页面并提取题干与选项文本',
                steps: [
                  { action: 'snapshot', includeScreenshot: false },
                  { action: 'extract', selector: 'main, article, .question, .quiz, body' }
                ]
              }
            ]
          }
        }
      }
    },
    {
      id: 'inkbridge-markdown-handout',
      title: 'Markdown 讲义与专著排版',
      category: '文档排版',
      author: 'InkBridge Editorial',
      version: '1.0.0',
      description: '将 Markdown 笔记转化为学术专著 / 纸墨讲义风格网页与打印版 PDF，支持 GFM 提示块、定理编号、边注与目录跳转。',
      tags: ['markdown', '讲义', '排版', 'pdf', '笔记', '学术'],
      builtin: false,
      defaultEnabled: false,
      capabilities: ['actions', 'slashCommands', 'skills'],
      sourceUrl: 'https://github.com/commonmark/commonmark-spec',
      manifest: {
        name: 'inkbridge-markdown-handout',
        version: '1.0.0',
        description: '将 Markdown 转化为纸墨风学术讲义，支持 GFM 提示块、定理框、目录与打印分页。',
        dshGo: {
          v: 2,
          title: { zh: 'Markdown 讲义排版', en: 'Markdown Handout' },
          actions: [
            {
              id: 'md-handout',
              label: '生成纸墨风讲义',
              effect: { type: 'insert', text: '请将当前内容排版为纸墨专著内页风格讲义（支持目录导航、GFM 提示块、数学公式标准排版与 @media print 打印留白）。' }
            }
          ],
          slashCommands: [
            {
              name: 'handout',
              label: '排版讲义文档',
              description: '创建或美化 Markdown 讲义与定理推导文档',
              hint: '输入讲义主题或大纲',
              effect: { type: 'insert', text: '请编写结构严谨、信息密度高、带 GFM 提示块与标准公式的 Markdown 讲义：' }
            }
          ],
          skills: [
            {
              id: 'markdown-editorial-handout',
              title: '纸墨讲义排版规范',
              description: '学术讲义级 Markdown 与 HTML/PDF 排版标准',
              body: '遵循去 AI 味的纸墨专著排版：克制留白与明确层级（标题、定理/例题左竖线提示块、紧凑表格），减少空洞修辞与卡片堆叠；所有公式用标准 LaTeX/上下分式；配套打印 @page 规则避免标题孤行和公式跨页截断。'
            }
          ]
        }
      }
    },
    {
      id: 'inkbridge-a11y-contrast-audit',
      title: '无障碍对比度与焦点审计',
      category: '教学审计',
      author: 'InkBridge A11y',
      version: '1.0.0',
      description: '自动检测课件正文与按钮的 WCAG 对比度、缺失 aria-label 的图标按钮、图片 alt 文本以及键盘焦点顺序问题。',
      tags: ['a11y', '无障碍', '对比度', 'wcag', 'aria', '审计'],
      builtin: false,
      defaultEnabled: false,
      capabilities: ['actions', 'checks', 'skills'],
      sourceUrl: 'https://github.com/dequelabs/axe-core',
      manifest: {
        name: 'inkbridge-a11y-contrast-audit',
        version: '1.0.0',
        description: '检测 WCAG 文本对比度、图标按钮无障碍名称、图片替代文本与标题层级断层。',
        dshGo: {
          v: 2,
          title: { zh: '无障碍对比度审计', en: 'A11y Contrast Audit' },
          actions: [
            {
              id: 'audit-a11y',
              label: '运行无障碍对比度审计',
              effect: { type: 'insert', text: '请运行无障碍对比度审计插件（inkbridge-a11y-contrast-audit），修复 WCAG 对比度不足、缺失 aria-label 与图片 alt 的问题并复查。' }
            }
          ],
          checks: [
            {
              id: 'inkbridge-a11y-contrast-audit',
              title: '无障碍对比度审计',
              description: '检测正文/控件 WCAG 对比度、缺失可访问名称的按钮与无 alt 图片。',
              builtinCheck: 'a11y-contrast'
            }
          ],
          skills: [
            {
              id: 'a11y-wcag-audit',
              title: 'WCAG 无障碍与高对比度规范',
              description: '保障课堂大屏与平板阅读清晰度的对比度与语义规范',
              body: '正文文字与背景对比度 ≥4.5:1（大字与关键图标 ≥3:1）；纯图标按钮必须带 aria-label；有意义图片提供 alt；保持 h1→h2→h3 连续层级并为交互控件保留可见 :focus-visible 轮廓。'
            }
          ]
        }
      }
    },
    {
      id: 'inkbridge-chem-structure',
      title: '化学结构式与方程式助手',
      category: '数理学科',
      author: 'InkBridge Chem',
      version: '1.0.0',
      description: '标准排版化学分子式上下标、离子电荷、可逆反应条件与矢量 SVG 键线式结构图，支持配平核对。',
      tags: ['化学', '分子式', '键线式', '方程式', 'svg', '学科'],
      builtin: false,
      defaultEnabled: false,
      capabilities: ['actions', 'slashCommands', 'skills'],
      sourceUrl: 'https://github.com/reymond-group/smilesDrawer',
      manifest: {
        name: 'inkbridge-chem-structure',
        version: '1.0.0',
        description: '化学分子式上下标、离子电荷、反应条件箭头与 SVG 键线式结构图绘制。',
        dshGo: {
          v: 2,
          title: { zh: '化学结构式助手', en: 'Chem Structure' },
          actions: [
            {
              id: 'chem-diagram',
              label: '绘制化学结构与方程式',
              effect: { type: 'insert', text: '请制作化学结构式与反应机理交互课件：所有分子式原子数用 <sub>、电荷用 <sup>，反应条件写在箭头上下，结构式用精确矢量 SVG 键线式绘制。' }
            }
          ],
          slashCommands: [
            {
              name: 'chem',
              label: '化学分子与反应式',
              description: '生成规范上下标化学方程式与 SVG 键线式图解',
              hint: '输入物质名称或反应方程式',
              effect: { type: 'insert', text: '请以标准化学排版与矢量 SVG 结构图讲解以下反应或分子：' }
            }
          ],
          skills: [
            {
              id: 'chem-typesetting',
              title: '化学排版与 SVG 键线式规范',
              description: '化学分子式上下标、离子电荷、条件箭头与键线式规范',
              body: '严禁写出 H2SO4、Fe3+、-> 等原始 ASCII 化学式；必须渲染为 H<sub>2</sub>SO<sub>4</sub>、Fe<sup>3+</sup> 与上下标注温度/催化剂的反应箭头（⇌、→、↑、↓）；有机键线式采用标准 120° 苯环/锯齿链 SVG 矢量绘制，杂原子精准断开键线不压字。'
            }
          ]
        }
      }
    },
    {
      id: 'inkbridge-code-playground',
      title: '算法与数据结构步进演示',
      category: '开发工具',
      author: 'InkBridge CS',
      version: '1.0.0',
      description: '将排序、链表、树、图遍历与动态规划转化为可单步前进/回退的交互可视化沙盒，同步高亮伪代码当前行与变量表。',
      tags: ['算法', '数据结构', '单步', '可视化', 'dp', '代码'],
      builtin: false,
      defaultEnabled: false,
      capabilities: ['actions', 'slashCommands', 'skills'],
      sourceUrl: 'https://github.com/algorithm-visualizer/algorithm-visualizer',
      manifest: {
        name: 'inkbridge-code-playground',
        version: '1.0.0',
        description: '算法步进执行可视化：同步高亮当前代码行、内存状态快照与复杂度分析。',
        dshGo: {
          v: 2,
          title: { zh: '算法步进演示', en: 'Algorithm Stepper' },
          actions: [
            {
              id: 'algo-stepper',
              label: '构建算法步进沙盒',
              effect: { type: 'insert', text: '请将当前算法做成支持“上一步/下一步/播放/速度/自定义输入”的状态机步进可视化课件，右侧同步高亮执行行与变量状态。' }
            }
          ],
          slashCommands: [
            {
              name: 'algo',
              label: '算法步进可视化',
              description: '创建带代码高亮同步与状态回放的算法教学沙盒',
              hint: '输入算法或数据结构名',
              effect: { type: 'insert', text: '请制作带伪代码行高亮与完整回退快照的交互算法步进可视化：' }
            }
          ],
          skills: [
            {
              id: 'algorithm-stepper-pattern',
              title: '算法状态快照步进模式',
              description: '预录状态快照数组实现无卡顿双向步进可视化',
              body: '算法可视化优先采用“预执行生成不可变 frames[] 状态快照”架构，支持任意拖动进度条、上一步/下一步与自动播放；每帧记录 activeLine、vars、highlights 与中文单步说明，复杂度 O(n log₂ n) 等数学记号严格规范排版。'
            }
          ]
        }
      }
    }
  ]);
}
