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
| **NeuTTS Runtime & NeuTTS Mini 1** | v2.1.0（rev `0d00c585`） | 本地端侧 24kHz 神经语音合成引擎与 78.5 MB 核心模型权重（`Packages/NeuTTSRuntime/`，无遥测编译，权重按需下载） | https://github.com/neuphonic/neutts · https://huggingface.co/neuphonic/neutts-mini-1 | NeuTTS Open License v1.1（[原文](Packages/NeuTTSRuntime/LICENSE)） |
| **Qwen3-TTS 组件** | 随 NeuTTS Mini 1 模型引入 | NeuTTS Mini 1 解码器 12Hz 量化输出投影与主干分词词表 | https://github.com/QwenLM/Qwen3-TTS | Apache-2.0 |
| **ggml / jieba / pypinyin / ICU 78.3** | 随 `NeuTTS.xcframework` 编译内嵌 | 端侧张量推理（ggml）、中文分词与拼音 G2P（jieba / pypinyin）、文本归一化（裁剪版 ICU 78.3） | 见 `Packages/NeuTTSRuntime/THIRD_PARTY_NOTICES.md` | MIT / Apache-2.0 / Unicode License v3 |
| **Google FLEURS / Meta FLoRes** | `cmn_hans_cn` 参考样本 | 内置中文参考音色 `lin` / `jun` / `wei` 音频向量与参考转写文本（`Packages/NeuTTSRuntime/Resources/Voices/`） | https://huggingface.co/datasets/google/fleurs · https://github.com/facebookresearch/flores | CC BY 4.0 / CC BY-SA 4.0（降噪管线 OpenMDW 1.1） |
| **sherpa-onnx** | v2.0.4（iOS / macOS `shared-onnxruntime-static` XCFramework） | 本地离线语音识别与 VAD C/Swift 运行时（`Packages/InkBridgeKit/Package.swift`） | https://github.com/k2-fsa/sherpa-onnx | Apache-2.0 |
| **ONNX Runtime** | 静态内嵌于 `sherpa-onnx` v2.0.4 XCFramework | 端侧 ONNX 神经网络推理引擎 | https://github.com/microsoft/onnxruntime | MIT |
| **Silero VAD** | v5 int8（`silero_vad.int8.onnx`） | 本地实时语音活动检测与零等待断句（随 `InkBridgeKit` 内置） | https://github.com/snakers4/silero-vad | MIT |
| **SenseVoice-Small** | `2024-07-17` int8（阿里 FunASR） | 本地离线抗口音普通话与中英混说语音识别模型权重（运行时按需下载） | https://github.com/FunAudioLLM/SenseVoice · https://huggingface.co/FunAudioLLM/SenseVoiceSmall | FunASR Model License v1.1（允许商用） |
| **pdf-lib**（含 `@pdf-lib/standard-fonts`、`@pdf-lib/upng`、`pako`、`tslib`） | v1.17.1 | 课件工坊（`experiments/HTMLAgent/`）离线 PDF 制作、页面增删重排旋转、合并拆分、页眉页脚、水印印章、图文叠加与表单填写引擎（离线打包入 `native/Packed/editor.html`） | https://github.com/Hopding/pdf-lib | MIT（依赖含 MIT / Zlib / 0BSD） |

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

---

### 8. NeuTTS Runtime & NeuTTS Mini 1（NeuTTS Open License v1.1）

- 上游仓库：https://github.com/neuphonic/neutts （Tag `v2.1.0`，构建参数 `NEUTTS_TELEMETRY_DEFAULT=-1`、`NEUTTS_TELEMETRY_URL=""`、`-DNEUTTS_JAPANESE=OFF`，已彻底编译移除遥测与日语 OpenJTalk/MeCab）
- 模型仓库：https://huggingface.co/neuphonic/neutts-mini-1 （锁定 revision `0d00c58515ae2063ef41a9781a64005a0bab6ed0`，运行时按需下载并进行 SHA-256 校验，未随代码仓库分发权重）
- 本地完整协议与归属文件：`Packages/NeuTTSRuntime/LICENSE`、`Packages/NeuTTSRuntime/THIRD_PARTY_NOTICES.md`
- 关键授权摘要：
  - Copyright 2025–2026 Neuphonic Limited。
  - 允许免费用于非商业、科研用途，以及年营收低于 1,000,000 美元（$1,000,000 USD）的商业实体使用、复制、修改与再分发；年营收达到或超过 1,000,000 美元的商业部署须另行获取 Neuphonic 商业许可。
  - 再分发须附带 `NeuTTS Open License v1.1` 全文及 `NOTICE` 归属声明，完整英文条款见仓库根目录内保留的 [Packages/NeuTTSRuntime/LICENSE](Packages/NeuTTSRuntime/LICENSE)。

---

### 9. Qwen3-TTS 派生组件（Apache License 2.0）

- 上游来源：https://github.com/QwenLM/Qwen3-TTS
- 归属范围：NeuTTS Mini 1 解码器中的 12Hz 量化输出投影与主干模型中的长度计数分词词表（Copyright 2026 Alibaba Cloud）按 Apache License 2.0 条款授权。

```text
Copyright 2026 Alibaba Cloud

Licensed under the Apache License, Version 2.0 (the "License");
you may not use this file except in compliance with the License.
You may obtain a copy of the License at

    http://www.apache.org/licenses/LICENSE-2.0

Unless required by applicable law or agreed to in writing, software
distributed under the License is distributed on an "AS IS" BASIS,
WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
See the License for the specific language governing permissions and
limitations under the License.
```

---

### 10. NeuTTS 运行时内嵌开源组件（ggml / jieba / pypinyin / ICU 78.3）

`Packages/NeuTTSRuntime/Frameworks/NeuTTS.xcframework` 内静态编译了以下上游开源组件（各自完整许可证副本亦随 Framework 内嵌于 `licenses/` 目录）：

- **ggml**（commit `d9fe7bff3d2bf4d077e25c654486d02c321734aa`，含 Neuphonic 扩展）、**llamafile 矩阵乘法**（Copyright 2024 Mozilla Foundation）、**YaRN 旋转位置编码**（Copyright 2023 Jeffrey Quesnelle & Bowen Peng）、**llama.cpp Unicode 表与 BPE 分词器**、**Arm Optimized Routines**（`exp`/`sin`）：均采用 **MIT License**。
- **SentencePiece Unigram 分词器**（Copyright 2016 Google Inc.）：采用 **Apache License 2.0**。
- **jieba（C++ 移植与中文词典）** 与 **pypinyin / pypinyin-dict (`large_pinyin`)**（编入 `neutts-data/zh_g2p.bin`）：均采用 **MIT License**。
- **ICU 78.3（International Components for Unicode，裁剪静态编译 ~0.8 MB 数据）**：采用 **Unicode License v3**（https://www.unicode.org/license.txt）。

```text
UNICODE LICENSE V3

COPYRIGHT AND PERMISSION NOTICE

Copyright © 1991-2026 Unicode, Inc. All rights reserved.

Permission is hereby granted, free of charge, to any person obtaining a copy
of the Unicode data files and any associated documentation (the "Data Files")
or Unicode software and any associated documentation (the "Software") to deal
in the Data Files or Software without restriction, including without
limitation the rights to use, copy, modify, merge, publish, distribute, and/or
sell copies of the Data Files or Software, and to permit persons to whom the
Data Files or Software are furnished to do so, provided that either (a) this
copyright and permission notice appear with all copies of the Data Files or
Software, or (b) this copyright and permission notice appear in associated
Documentation.

THE DATA FILES AND SOFTWARE ARE PROVIDED "AS IS", WITHOUT WARRANTY OF ANY
KIND, EXPRESS OR IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF
MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT OF
THIRD PARTY RIGHTS.
```

---

### 11. 预置中文参考音色数据集归属（Google FLEURS & Meta FLoRes）

随 `Packages/NeuTTSRuntime/Resources/Voices/` 内置的三组中文参考音色向量（`lin.mtv`、`jun.mtv`、`wei.mtv`）及其参考转写文本（`voices.json`）来自 `neuphonic/neutts` v2.1.0 官方预置集：

- **Google FLEURS**（Conneau et al., 2022，`cmn_hans_cn` 录音样本 `17026845897337153619` / `3985004303504002085` / `12644417971489582797`）：采用 **Creative Commons Attribution 4.0 International (CC BY 4.0)**（https://creativecommons.org/licenses/by/4.0/ ，数据源：https://huggingface.co/datasets/google/fleurs ）。
- **Meta FLoRes 参考转写文本**（`voices.json` 中与上述录音对应的参考句）：采用 **Creative Commons Attribution-ShareAlike 4.0 International (CC BY-SA 4.0)**（https://creativecommons.org/licenses/by-sa/4.0/ ，仓库：https://github.com/facebookresearch/flores ）。
- **语音降噪处理归属**：`lin.mtv` 与 `jun.mtv` 的参考录音经 NVIDIA NemotronLabs RE-USE 管线去噪处理（OpenMDW 1.1）。
- **同音色英文伴侣参考向量**：`lin_en.mtv`、`jun_en.mtv`、`wei_en.mtv` 均由本项目离线使用 NeuTTS Mini 1 从上述同一组预置中文参考音色同源派生（参考句为自编英文测试句 `"The clear line passes through points A, B, C, F, H, and X."`），用于中英混排标准单字母与英文专词朗读，未引入新的第三方数据集或外部依赖。

---

### 12. sherpa-onnx v2.0.4（Apache License 2.0）

- 仓库地址：https://github.com/k2-fsa/sherpa-onnx
- 引入产物（`Packages/InkBridgeKit/Package.swift` 条件 `.binaryTarget`）：
  - iOS：`sherpa-onnx-v2.0.4-ios-shared-onnxruntime-static.xcframework.zip`（SHA-256: `0b32e79eb69e2bca443ec173a84045e91415293eb772abc64822097f0d5d5c15`）
  - macOS：`sherpa-onnx-v2.0.4-macos-shared-onnxruntime-static.xcframework.zip`（SHA-256: `cbd9bcae9fdb40bae1ed1420ac5d51ee22f1a6c8a472cfe3ed75d41aa9e3a075`）

```text
Copyright (c) 2022-2026 Xiaomi Corporation / k2-fsa contributors

Licensed under the Apache License, Version 2.0 (the "License");
you may not use this file except in compliance with the License.
You may obtain a copy of the License at

    http://www.apache.org/licenses/LICENSE-2.0

Unless required by applicable law or agreed to in writing, software
distributed under the License is distributed on an "AS IS" BASIS,
WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
See the License for the specific language governing permissions and
limitations under the License.
```

---

### 13. ONNX Runtime（MIT License）

- 仓库地址：https://github.com/microsoft/onnxruntime
- 引入方式：静态链接内嵌于上述 `sherpa-onnx` v2.0.4 官方 `shared-onnxruntime-static` XCFramework 中。

```text
MIT License

Copyright (c) Microsoft Corporation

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
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN
THE SOFTWARE.
```

---

### 14. Silero VAD v5（MIT License）

- 仓库地址：https://github.com/snakers4/silero-vad
- 本地内置资源：`Packages/InkBridgeKit/Sources/InkBridgeKit/Resources/Voice/silero_vad.int8.onnx`（212,860 bytes，SHA-256: `c36d490aff5ab924ca6c7aeec4d8f6bd3d22db6fa17611b9c5b17eae58ac3a20`）

```text
MIT License

Copyright (c) 2020-2026 Silero Team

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
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN
THE SOFTWARE.
```

---

### 15. SenseVoice-Small（FunASR Model License v1.1）

- 官方仓库与模型页：
  - https://github.com/FunAudioLLM/SenseVoice
  - https://huggingface.co/FunAudioLLM/SenseVoiceSmall
  - 许可证全文：https://huggingface.co/FunAudioLLM/SenseVoiceSmall/blob/main/LICENSE
- 导出权重来源（运行时按需下载，未入库）：`csukuangfj/sherpa-onnx-sense-voice-zh-en-ja-ko-yue-2024-07-17`
  - `model.int8.onnx`（239,233,841 bytes，SHA-256: `c71f0ce00bec95b07744e116345e33d8cbbe08cef896382cf907bf4b51a2cd51`）
  - `tokens.txt`（315,894 bytes，SHA-256: `f449eb28dc567533d7fa59be34e2abca8784f771850c78a47fb731a31429a1dc`）
- 授权说明：基于阿里通义实验室 FunASR Model License v1.1 开源协议发布，允许学术研究与商业用途（包含分发与集成部署），须保留上游版权与协议归属声明；严禁用于违法违规用途，模型按“现状（AS IS）”提供且不附带明示或默示担保。

---

### 16. pdf-lib v1.17.1 及离线打包依赖（MIT / Zlib / 0BSD）

- 官方仓库：https://github.com/Hopding/pdf-lib
- 引入位置：`experiments/HTMLAgent/package.json`（经 `experiments/HTMLAgent/scripts/bundle.mjs` 离线打入 `experiments/HTMLAgent/native/Packed/editor.html`，完整协议同步生成于 `experiments/HTMLAgent/native/Packed/THIRD_PARTY.txt`）
- 包含子模块与许可：
  - `pdf-lib` v1.17.1 — MIT License（Copyright (c) 2019 Andrew Dillon）
  - `@pdf-lib/standard-fonts` v1.0.0 — MIT License（Copyright (c) 2018 Andrew Dillon）
  - `@pdf-lib/upng` v1.0.1 — MIT License（Copyright (c) 2017 Photopea）
  - `pako` v1.0.11 — MIT License / Zlib License（Copyright (C) 2014-2017 Vitaly Puzrin and Andrei Tuputcyn）
  - `tslib` v2.9.1 — 0BSD License（Copyright (c) Microsoft Corporation；npm 声明依赖，Safari 17 目标打包时由 esbuild tree-shaking 移除）

```text
MIT License

Copyright (c) 2019 Andrew Dillon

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
