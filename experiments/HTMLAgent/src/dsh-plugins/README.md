# DSH Go 插件适配

基于 [DSH Go 的 9a2c6fe1 快照](https://github.com/ccch1mneyyy/dsh-go/tree/9a2c6fe1f1323c2e1cf013cd44e453a0ef8190f2)，对应 DSH Go 2.3.3。下列 SDK 与示例各自附带相同的 MIT 许可，见本目录 LICENSE。

| 文件 | 上游来源 | 适配方式 |
| --- | --- | --- |
| bridge/limits.js | sdk/plugin-kit/lib/bridge/limits.js | 保留协议字段和限额 |
| bridge/manifest.js、effects.js、util.js、surfaces-v15.js | sdk/plugin-kit/lib/bridge 同名文件 | 保留清单解析、注册匹配、动作渲染及返回值校验。移除 Node 文件系统、宿主设备、外链和命令执行相关代码。UTF-8 计数使用 TextEncoder |
| toolbox.js、toolbox.json | examples/plugins/dsh-go-example-toolbox/lib/index.js 和 package.json | 保留输入框统计、列表和选模板的原生处理函数。用课件交互回归替换日报，移除会话标记和轮数示例 |
| quick.json | examples/plugins/dsh-go-example-quick/package.json | 仅保留静态总结动作，移除剪贴板及文件写入 |

工坊将插件动作集中到插件菜单。外部插件只导入 package.json 中的声明式动作，每个动作支持一个 insert 或 toast 效果。不会执行安装钩子、加载外部 JavaScript、启动 Node 或读取设备文件。墨页提供的两个内置课件诊断脚本在独立 WebKit 预览中运行。

以下是可直接粘贴的 package.json 示例。

```json
{
  "name": "lesson-math",
  "version": "1.0.0",
  "dshGo": {
    "v": 1,
    "title": "数学课件",
    "contributes": {
      "composer.actions": [
        {
          "id": "review",
          "label": "检查公式",
          "effect": {"type":"insert","text":"检查公式渲染和符号一致性，验证每一步答案显示顺序。"}
        }
      ]
    }
  }
}
```
