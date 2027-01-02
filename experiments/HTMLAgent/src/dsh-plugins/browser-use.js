// InkBridge 默认启用的浏览器交互操控插件（借鉴开源 browser-use / page-agent DOM 蒸馏与操作模型）。
// 所有操作均通过原生隔离 ResearchBrowser 桥接执行，绝不暴露编辑壳权限或凭据。

export const BROWSER_USE_PLUGIN_ID = 'inkbridge-browser-use';

export const browserUseManifest = {
  name: BROWSER_USE_PLUGIN_ID,
  version: '1.0.0',
  description: '启用交互式 Browser-Use 操控：DOM 可交互元素编号蒸馏、点击/填写/滚动/按键/提取与截图复核，支持公开网页与工程/本地文件。',
  dshGo: {
    v: 2,
    title: { zh: 'Browser-Use 浏览器操控', en: 'Browser Use' },
    icon: 'globe',
    contributes: {
      'composer.actions': [
        {
          id: 'inspect-page',
          label: { zh: '分析当前网页', en: 'Inspect Page' },
          effect: {
            type: 'insert',
            text: '/browser-use 请先 snapshot 当前浏览器页面，列出可交互元素与主要信息，再按我接下来的指示操作。'
          }
        },
        {
          id: 'extract-notes',
          label: { zh: '提取网页资料', en: 'Extract Notes' },
          effect: {
            type: 'insert',
            text: '/browser-use 请读取当前浏览器页面正文、结构化表格与关键链接，提炼成可供课件直接引用的要点。'
          }
        }
      ]
    },
    slashCommands: [
      {
        name: 'browser-use-extract',
        label: '提取网页结构化内容',
        description: '使用 Browser-Use 抓取当前网页正文、表格与公式要点',
        hint: '可选补充提取目标',
        effect: {
          type: 'insert',
          text: '/browser-use 提取当前页面的核心内容、数据表格与关键概念。'
        }
      }
    ],
    skills: [
      {
        id: 'browser-use-agent',
        title: 'Browser-Use 交互规范',
        description: '使用 browser_use 工具进行 DOM 蒸馏、稳健点击填写、等待加载与截图验证',
        body: '执行浏览器操控任务时，先通过 browser_use(action:"snapshot") 获取带 data-ink-bidx 编号的可交互元素清单与正文摘要；优先使用索引 index 精准执行 click/fill/select/press/scroll/extract；每步涉及页面跳转或表单提交后再次 snapshot 或附截图复核结果；严禁在页面中注入凭据或越权访问编辑壳。'
      }
    ],
    browserUse: {
      allowedActions: ['open', 'open_file', 'snapshot', 'click', 'fill', 'select', 'press', 'scroll', 'hover', 'wait', 'extract', 'back', 'forward'],
      extractHint: '优先提取结构化正文、标题层级、表格与可交互控件索引。',
      presets: [
        {
          id: 'snapshot-current',
          label: '蒸馏当前页面元素',
          description: '获取当前浏览页面的可交互元素编号与正文摘要',
          steps: [{ action: 'snapshot', includeScreenshot: true }]
        },
        {
          id: 'extract-article',
          label: '提炼当前页正文',
          description: '提取当前页面的核心文本、列表与表格数据',
          steps: [{ action: 'extract', selector: 'main, article, body' }]
        }
      ]
    }
  }
};
