# 墨页（InkBridge）第三方开源组件与许可证声明

本文档列明「墨页（InkBridge）」在 iPadOS 客户端底座、本地 Swift Package 及离线前端渲染引擎中所使用或引入的第三方开源组件、官方来源与许可证文本。课件编辑器包含 AGPL-3.0 及其他许可的代码，各组件的来源与许可见下表及编辑器打包的 THIRD_PARTY.txt。

---

## 组件总览

| 组件名称 | 版本 / 分支 | 用途与存放位置 | 开源来源 | 许可证 |
| :--- | :--- | :--- | :--- | :--- |
| **DSH Go** | [9a2c6fe1](https://github.com/ccch1mneyyy/dsh-Go/tree/9a2c6fe1f1323c2e1cf013cd44e453a0ef8190f2) | 编程助手协作、权限、接口、网页操作和适配的对话与设置界面 | [上游许可](https://github.com/ccch1mneyyy/dsh-Go/blob/9a2c6fe1f1323c2e1cf013cd44e453a0ef8190f2/LICENSE) | [AGPL-3.0](experiments/HTMLAgent/src/dsh-go/LICENSE) |
| **PiPilot** | 经 DSH Go 引入 | 对话、输入和设置组件的相关部分 | [上游说明](https://github.com/ccch1mneyyy/dsh-Go/blob/9a2c6fe1f1323c2e1cf013cd44e453a0ef8190f2/THIRD_PARTY_NOTICES.md) | [MIT](experiments/HTMLAgent/src/dsh-go/COMPOSER_LICENSE) |
| **DSH Go plugin-kit 与插件示例** | 9a2c6fe1 | 插件清单、效果和工具箱 | [文件对应关系](experiments/HTMLAgent/src/dsh-plugins/README.md) | [MIT](experiments/HTMLAgent/src/dsh-plugins/LICENSE) |
| **OwlLuna** | 主线快照（2026） | iPadOS 原生笔记、PencilKit 画布、工具托盘、外接演示与文档库底座（`ios-app/`） | https://github.com/owaisazmal/OwlLuna | MIT |
| **ZIPFoundation** | v0.9.21（Swift Package，`Packages/InkBridgeKit`） | ZIP 讲义包本地解压与归档（无系统私有依赖） | https://github.com/weichsel/ZIPFoundation | MIT |
| **FlyingFox** | v0.29.0（Swift Package，`Packages/InkBridgeKit`） | iPad 局域网轻量异步 HTTP 服务器（无线传输讲义包） | https://github.com/swhitty/FlyingFox | MIT |
| **KaTeX** | v0.19.1 | 离线 LaTeX 数学公式排版引擎与完整字体集（`vendor/katex/`） | https://github.com/KaTeX/KaTeX | MIT |
| **function-plot** | v1.26.1 | 离线 2D 函数图像交互式绘制引擎（`vendor/function-plot/function-plot.js`） | https://github.com/mauriciopoppe/function-plot | MIT |
| **JSXGraph** | v1.14.4 | 离线动态二维几何构造与交互式画板引擎（`vendor/jsxgraph/`） | https://github.com/jsxgraph/jsxgraph | MIT（双许可按 MIT 选项引入） |
| **D3 模块集**（`d3-axis`, `d3-color`, `d3-format`, `d3-interpolate`, `d3-scale`, `d3-selection`, `d3-shape`, `d3-zoom`） | v3 / v4（内嵌于 `function-plot@1.26.1` UMD 包中） | `function-plot` 底层坐标轴、缩放与 SVG 渲染依赖 | https://github.com/d3 | ISC |
| **Archivo / Bricolage Grotesque / Fraunces** | 随 OwlLuna 内置 | iPadOS 界面排版字体（`ios-app/OwlLuna/Resources/Fonts/`） | 见 `ios-app/OwlLuna/Resources/Fonts/OFL-*.txt` | SIL OFL 1.1 |

---

## 完整许可证原文

### 1. OwlLuna（MIT License）

- 仓库地址：https://github.com/owaisazmal/OwlLuna
- 本地保留文件：`ios-app/LICENSE`

```text
MIT License

Copyright (c) 2024-2026 Owais Khan

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
```

---

### 2. ZIPFoundation（MIT License）

- 仓库地址：https://github.com/weichsel/ZIPFoundation

```text
MIT License

Copyright (c) 2017-2026 Thomas Zoechling (https://www.peakstep.com)

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
```

---

### 3. FlyingFox（MIT License）

- 仓库地址：https://github.com/swhitty/FlyingFox

```text
MIT License

Copyright (c) 2022 Simon Whitty

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
```

---

### 4. KaTeX v0.19.1（MIT License）

- 仓库地址：https://github.com/KaTeX/KaTeX
- 发行包来源：https://github.com/KaTeX/KaTeX/releases/download/v0.19.1/katex.zip
- 本地目录与许可证：`vendor/katex/`、`vendor/katex/LICENSE`

```text
The MIT License (MIT)

Copyright (c) 2013-2020 Khan Academy and other contributors

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
```

---

### 5. function-plot v1.26.1（MIT License）

- 仓库地址：https://github.com/mauriciopoppe/function-plot
- 发行包来源：https://cdn.jsdelivr.net/npm/function-plot@1.26.1/dist/function-plot.js
- 本地目录与许可证：`vendor/function-plot/`、`vendor/function-plot/LICENSE`
- 注：`function-plot.js` 为官方预编译自包含 UMD 包，已内嵌运行时所需的 `d3-*`（ISC）及 `built-in-math-eval`、`interval-arithmetic-eval`、`events`（MIT）模块，离线使用时无需额外加载外部脚本。

```text
MIT License

Copyright (c) 2015 Mauricio Poppe

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
```

---

### 6. D3 模块集（ISC License，内嵌于 `function-plot`）

- 涵盖模块：`d3-axis` (`^3.0.0`)、`d3-color` (`^3.1.0`)、`d3-format` (`^3.1.0`)、`d3-interpolate` (`^3.0.1`)、`d3-scale` (`^4.0.2`)、`d3-selection` (`^3.0.0`)、`d3-shape` (`^3.1.0`)、`d3-zoom` (`^3.0.0`)
- 仓库地址：https://github.com/d3

```text
Copyright 2010-2026 Mike Bostock

Permission to use, copy, modify, and/or distribute this software for any purpose
with or without fee is hereby granted, provided that the above copyright notice
and this permission notice appear in all copies.

THE SOFTWARE IS PROVIDED "AS IS" AND THE AUTHOR DISCLAIMS ALL WARRANTIES WITH
REGARD TO THIS SOFTWARE INCLUDING ALL IMPLIED WARRANTIES OF MERCHANTABILITY AND
FITNESS. IN NO EVENT SHALL THE AUTHOR BE LIABLE FOR ANY SPECIAL, DIRECT,
INDIRECT, OR CONSEQUENTIAL DAMAGES OR ANY DAMAGES WHATSOEVER RESULTING FROM LOSS
OF USE, DATA OR PROFITS, WHETHER IN AN ACTION OF CONTRACT, NEGLIGENCE OR OTHER
TORTIOUS ACTION, ARISING OUT OF OR IN CONNECTION WITH THE USE OR PERFORMANCE OF
THIS SOFTWARE.
```

---

### 7. JSXGraph v1.14.4（MIT License，双许可中按 MIT 选项引入）

- 仓库地址：https://github.com/jsxgraph/jsxgraph
- 版本发布页：https://github.com/jsxgraph/jsxgraph/releases/tag/v1.14.4
- 发行包来源：https://registry.npmjs.org/jsxgraph/-/jsxgraph-1.14.4.tgz
- 发行包完整性校验（SRI SHA-512）：`sha512-RefWP1eJxgbOdKXCXbEUnwb+t+CX9kzqg6zWblTSVPa9liBSCS805WdfY7XRxv0wnpdMMkJUGkXf/FJHa54Qxw==`
- 本地目录与完整许可证：`vendor/jsxgraph/`、`vendor/jsxgraph/LICENSE.MIT`
- 引入文件与 SHA-256 摘要：
  - `vendor/jsxgraph/jsxgraphcore.js`（996,717 bytes）：`b45b9040a63b888f90eefb3514f47b25be94e0f785379452ccacffcf924e26b6`
  - `vendor/jsxgraph/jsxgraph.css`（4,822 bytes）：`03899cf509a058c131b898f3ffaf01e99f26bd91c681515647c76ded470562ee`
  - `vendor/jsxgraph/LICENSE.MIT`（1,201 bytes）：`43e325001487de7f09745fbe086b054bb1b70d4ab58060e87153849365b23ff1`

```text
Copyright (C) 2008-2012

        Matthias Ehmann
        Michael Gerhaeuser
        Carsten Miller
        Bianca Valentin
        Alfred Wassermann
        Peter Wilfahrt

  Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

  The above copyright notice and this permission notice shall be included in
all copies or substantial portions of the Software.

  THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE USE OR PERFORMANCE OF
THIS SOFTWARE.
```
