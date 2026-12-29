// Adapted from DSH Go 9a2c6fe1 · MIT · Copyright (c) 2026 DSH-TUI (ccch1mneyyy). See LICENSE.
export const name = 'dsh-go-example-toolbox'

const TEMPLATES = [
  { id: 'review', title: '代码评审', text: '评审这段改动，先说风险最高的问题。' },
  { id: 'regression', title: '交互回归', text: '阅读当前页面的代码，列出关键交互，逐项执行并验证结果，修复后重新运行。' },
]

export function apply(ctx) {
  ctx.inject(['dshGo'], (ctx) => {
    ctx.dshGo.on('count', (scope) => ({ toast: `输入框里有 ${[...(scope.draft ?? '')].length} 个字` }))

    ctx.dshGo.panel('picker', {
      view: {
        type: 'list',
        items: TEMPLATES.map((t) => ({ title: t.title, action: { id: 'use', args: { id: t.id } } })),
      },
      actions: {
        use: (scope, event) => ({ insert: TEMPLATES.find((t) => t.id === event.value?.id)?.text ?? '' }),
      },
    })
  })
}
