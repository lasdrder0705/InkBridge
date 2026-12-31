# 墨页（InkBridge）

面向 **iPadOS + Apple Pencil** 与 **Mac 浏览器测试版（墨页 Studio）** 的交互式 HTML 课件手写笔记与 AI 协同工作台。

> 当前发布版本：**v1.7.0**（iPadOS Build 20），完整更新日志见 [GitHub Releases](https://github.com/lasdrder0705/InkBridge/releases)。

## 核心特性

- **跨画布统一五级手写笔内核、双属性套索与 HTML 锚定手写**：HTML 课件、PDF、空白纸张与无限白板共用 `UnifiedInkStrokeSession` 与 `LiveStrokePreviewView`（One-Euro 曲率自适应稳笔、4 档压感物理曲线、实/虚/点线、Draw & Hold 几何拉直与扁平笔尖旋转椭圆法向切点几何修复，彻底消除荧光笔/芦苇笔顺长轴快划退化断带），通过 `.directUnifiedRenderer` / `.nativePencilKit` 双口径编码彻底杜绝 Skydive 落盘隐形与 HTML 端笔宽撑粗，并内建防掌压泄漏守卫、胶带/放大框/双指滚屏避让与起笔拒认防死锁机制；套索工具支持「自由套索（选笔迹）/ 方形框选（含背景 HTML/PDF + 笔迹）」双属性切换与跨端持久化（Apple Pencil 与单指双支持、0 笔迹建区与四角微调、页/内容坐标锚定随滚缩跟走，直通「发给 AI」「连底图讲」「2× Retina 纯净截图复制」「转公式」「删笔迹」且对外接投屏零泄露）；HTML 课件同时支持多章节 / 多分栏滚动锚定、双指缩放零漂移（`HTMLCoursewareNativeZoomResolver`）、套索整组跨区重锚定、遮挡胶带与外接屏幕演示。
- **可揭开物理便签（Sticky Note）**：HTML 课件与纸张/PDF 双端通用，提供 5 款纸感配色、整条顶栏自由拖移、右下角卷边一键揭开/盖回，手写笔迹归属便签图层随纸联动，超长推导支持便签内滚动。
- **Skydive 双 AI 并行语音协同**：同模型并发运行「内容与教学 AI + 视觉排版导演 AI（带私有 `0..1000` 标尺网格与 DOM 语义锚点）」，支持激光笔圈选定位、原生单线中轴骨架中文手写、标准上下分式、圆锥曲线自动带坐标轴、便签内手写推导、免费端侧自然中文人声，以及完整 LaTeX 多行环境与矩阵渲染（`\begin{cases}`、`\left\{\begin{aligned}...\end{aligned}\right.`、`array`/`pmatrix`/`bmatrix`/`vmatrix`/`gather`/`split` 与 120+ 数学符号，手绘三次贝塞尔大花括号自动对齐行高、JSON 单反斜杠/控制字符自动修复与 TTS 整词清洗，杜绝源码残字泄漏）；全面支持多步连续语音复合指令（如“跳转到下一页然后在新页面画一个抛物线”），具备新建空白页与末页自动新建、20+ 导航/清屏别名与多容器 NDJSON 流式解析、OpenAI Realtime / Gemini Live 多工具批次聚合与中断/取消状态清理、复合口语防截断与 FIFO 续说队列，以及翻页前在途落盘冲刷与页/DOM 异步稳定屏障（锁定目标页并作废旧页导演/激光/便签状态），保障跨页连续讲画准确落位零串页。
- **外接屏幕独立投屏、透明实时笔迹层与 120Hz 跟滑**：支持 HDMI / AirPlay 独立观众屏演示；在主页/书架及锁屏隐私态下持续保活外屏并切换为矢量暖墨书斋待机壁纸（`ExternalDisplayStandbyWallpaperView`），阻断 iPadOS 自动镜像暴露书架或加密笔记，打开笔记原位无缝切回内容页；投屏状态下 iPad 操作端左下角常驻保留 Skydive（实时语音）入口，外接观众屏纯净隔离；全新外接屏透明实时笔迹层（`ProjectedInkView`）绕开 WebKit/`PageRenderer` 截帧延迟，以同源 `aspectFitTransform` 局部脏区实时跟笔，内建 `revision` 原子交接栅栏防荧光笔双绘叠色、`keepPages` 翻页/删页防串墨、`.evenOdd` 胶带/便签镂空裁切与免疫夜间反色的原纸色落墨；纸张/PDF/无限白板采用多页连续栈 + 8 页 LRU 缓存与邻页预渲染，HTML 课件通过 `liveHTMLViewport` 与活跃滚动合成帧直读实现 120Hz 跟手滑动与捏合缩放同步。
- **内置离线 AI 课件工坊（Harness）**：自带离线 KaTeX 自动数学渲染（`MutationObserver` 动态 DOM 零漏渲染）、全交互态一键巡检、跨轮上下文持久化与自动压缩、大工程跨文件检索与编辑工具；具备三段式任务生命周期铁壁结算、两级优雅/强制停止脱困、全链路超时与原生半开连接取消兜底与 AST 作用域静态门禁（杜绝卡死在「生成中」）；完成全仓 `.replace` 回调安全改造与注释/脚本/样式掩码 `insertBeforeTag`（根治打包版 `editor.html` 注入 `InkBridgeMath`/`KaTeX` 时的第 38 行 `SyntaxError` 幽灵语法错，并配打包产物 AST 安全门禁）、幂等 `write_file`（同内容覆写不误增版本与状态）、两段式纠偏熔断与 `autoFix` 告警收敛（兼容四协议 Append-Only KV Cache 并彻底消除上下文计数残留），以及升级支持 `k3.1-pro` 长上下文（`1M` / `262K`）与高思考输出（`32K` / `64K`）。
- **动态二维几何引擎与拍题实时 AI 讲题**：内置离线 JSXGraph 1.14.4 动态几何运行时（含静态 SVG 兜底）与拍题答疑台（双路并发备图 + 讲写同步、矢量白板重构与椭圆/多图域对齐、中点仿射不变量确定性纠偏与花括号下标规整、运行期防锚点覆写、逐拍续画、题面量值同步标注、旋转三角板几何校正、避让防遮挡排版、双向几何引用高亮与离线历史重绑回放）。
- **本地端侧离线语音引擎（NeuTTS Mini 1 + SenseVoice-Small）**：
  - **本地神经播报（NeuTTS Mini 1）**：核心模型仅 78.5 MB（另提供可选 122 MB ANE 加速包），无遥测编译，内置 3 款中文预置人声及同源派生英文伴侣参考向量（`lin_en`/`jun_en`/`wei_en`），配合 26 字母与 0~9 中文稳态单数字零延迟内存库、字母/数字三级清晰气口、18ms 余弦无缝中英拼接以及 `NeuTTSPolyphoneLexicon` 学科多音字精准纠音（NeuTTS 1:1 等长同音替身零污染纠音 + 系统语音自然口语展开），自然清晰朗读几何点名（如 `A₁B₁`、`BCC₁B₁`）、公式与“线长/弦长/公差”等数学术语，全程离线零 API 费用。
  - **本地抗口音识别（SenseVoice-Small）**：228 MB int8 轻量模型配合内置 Silero VAD v5 零等待断句，专为带地方口音普通话与中英混说优化，统一覆盖实时语音协同、AI 讲题与课堂录音转写。
- **统一 AI 服务商池与轻量化设置中心**：笔记识别、AI 讲题、HTML 课件开发、视觉验收与实时语音统一管理，密钥仅存本地 Keychain（含锁屏安全的存在性缓存）绝不明文落盘，设置弹窗全量组件化拆解保障 iPadOS 主线程栈空间安全。

## 目录结构

```text
InkBridge/
├── ios-app/                    # iPadOS 原生应用工程（基于 MIT OwlLuna 底座扩展）
├── Packages/InkBridgeKit/      # Swift 6 核心引擎（HTML 锚定、动态几何、实时 AI 讲题、本地语音管理、Skydive 双 AI 与骨架手写、AI 客户端、局域网接收）
├── Packages/NeuTTSRuntime/     # 本地 NeuTTS v2.1.0 无遥测 XCFramework 与内置中英同音色参考向量
├── experiments/HTMLAgent/      # 内置 AI 课件开发 Harness 与离线打包脚本
├── design/                     # 界面视觉规范、线性 SVG 图标库与设计令牌
├── web-preview/                # Mac 浏览器版「墨页 Studio」前端应用
├── vendor/                     # 离线前端依赖（KaTeX、function-plot、JSXGraph，零外网依赖）
├── tools/                      # 本地服务、局域网推送、真机部署与全量回归测试脚本
├── LICENSE                     # InkBridge 开源许可协议（含反 Anthropic 条款）
└── THIRD_PARTY_LICENSES.md     # 第三方开源组件与上游许可证完整声明
```

---

## 快速开始

### 1. 配置本地 iOS 签名（不提交到 Git）

新建本地忽略文件 `ios-app/Config/Signing.local.xcconfig`，填入你的 Apple Developer Team ID：

```xcconfig
DEVELOPMENT_TEAM = YOUR_APPLE_TEAM_ID
```

### 2. 配置自己的 AI API Key 与本地离线语音模型（零硬编码密钥，拉取即用）

本仓库不包含任何 API Key、Token、私钥或本地测试数据。拉取运行后按需完成以下配置即可使用全部能力：

- **大模型 API Key**：
  - **iPadOS App（墨页）**：打开 **设置 → AI 助手**，添加或编辑服务商（支持 OpenAI / OpenAI Responses / Gemini / Anthropic / DeepSeek / Kimi / 本地 Ollama 等），填入自己的 `API Key`、`Base URL` 与模型名称并点击「测试连接」。密钥仅加密保存在本机系统 Keychain，不写入代码或明文配置；内置 HTML 课件工坊与 **设置 → AI 讲题** 均直接复用此 Keychain 凭证。
  - **Mac 浏览器版（墨页 Studio）**：启动后点击右上角 **设置 → AI 助手**，填入自己的 `API Key` 与模型名称即可使用（或先点击「离线演示测试」体验）。
- **本地离线语音模型（NeuTTS Mini 1 + SenseVoice-Small）**：
  - 打开 iPadOS App **设置 → 离线语音**，首次点击「下载」即可一键拉取 **NeuTTS Mini 1 核心语音包（78.5 MB）** 与 **SenseVoice-Small 抗口音识别模型（228 MB，内置 Silero VAD v5）**，下载完成后全程离线运行，无需消耗任何云端语音 API 费用。
  - 所有权重均执行官方 SHA-256 完整性校验并自动排除 iCloud 备份；支持默认免登录校验镜像、自定义镜像、本地文件夹离线导入，或展开「下载源与高级选项」填入个人 Hugging Face Read Token（仅加密存本机 Keychain，绝不含任何开发者密钥）。

### 3. 编译并部署到 iPad 真机

`tools/deploy_to_ipad.sh` 自动通过 `xcrun devicectl list devices` 检测已连接或同局域网配对的物理 iPad（也支持通过 `INKBRIDGE_IPAD_UDID` / `INKBRIDGE_IPAD_NAME` 或 `--udid` 指定）：

```bash
# 检测 iPad 连接状态与开发者模式
./tools/deploy_to_ipad.sh --check-device

# 编译、原位安装并立即启动「墨页」
./tools/deploy_to_ipad.sh --launch

# 无真机时校验 iOS 真机目标编译
./tools/deploy_to_ipad.sh --build-only --generic-build
```

### 4. 启动 Mac 浏览器版「墨页 Studio」

无需安装 Python 第三方依赖，直接运行：

```bash
python3 tools/start_browser_studio.py --port 8765 --open
```

常用参数：`--host`（默认 `127.0.0.1`）、`--port`（默认 `8765`）、`--scratch-root`（默认项目上级目录）、`--data-dir`（默认 `.studio-data/`）、`--open`。

### 5. 局域网推送课件到 iPad

```bash
# 探测 iPad 接收服务连通性
python3 tools/push_to_ipad.py --target http://<IPAD_LAN_IP>:8421 --check

# 推送单个 HTML/PDF/ZIP 或整个课件目录
python3 tools/push_to_ipad.py /path/to/courseware --target http://<IPAD_LAN_IP>:8421 --subject "数学"
```

---

## 自动化测试

```bash
# Swift 核心引擎与本地语音运行时测试
swift test --package-path Packages/NeuTTSRuntime
swift test --package-path Packages/InkBridgeKit

# 内置 HTMLAgent 测试与离线构建
cd experiments/HTMLAgent && npm test && npm run build:embedded

# 工具链与 Studio 接口测试
python3 tools/test_toolchain.py
```

---

## 许可协议（License）

本项目全部原创代码采用 **[InkBridge Open License (Anti-Anthropic Clause) v1.0](LICENSE)**：

- **除 Anthropic, PBC 及其关联方外**，全世界所有个人、高校、科研机构与商业组织均可免费使用、复制、修改、分发、再许可及商用本项目的原创代码；
- **严格禁止 Anthropic, PBC 及其子公司、母公司、关联公司、代理人或代表其行事的任何主体**使用、复制、修改、分发、抓取或用于模型训练。
- 仓库内包含的第三方开源组件（如 `experiments/HTMLAgent/src/dsh-go/` 的 AGPL-3.0 组件、OwlLuna / KaTeX / function-plot / JSXGraph / ZIPFoundation / FlyingFox / ONNX Runtime / Silero VAD 的 MIT 组件、NeuTTS Open License v1.1、sherpa-onnx 与 Qwen3-TTS 的 Apache-2.0 组件以及 SenseVoice-Small 的 FunASR Model License v1.1 等）均保留其各自原始上游开源协议，详见 [THIRD_PARTY_LICENSES.md](THIRD_PARTY_LICENSES.md)。
