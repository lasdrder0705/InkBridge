# Third-Party Notices — NeuTTSRuntime (InkBridge)

This local Swift Package wraps the **NeuTTS** on-device text-to-speech runtime (`neuphonic/neutts`, tag `v2.1.0`), built from source with telemetry compiled out (`NEUTTS_TELEMETRY_DEFAULT=-1`, `NEUTTS_TELEMETRY_URL=""`) and Japanese OpenJTalk/MeCab excluded (`-DNEUTTS_JAPANESE=OFF`).

## 1. NeuTTS Runtime & Model Weights

- **Copyright**: Copyright 2025–2026 Neuphonic Limited
- **Upstream**: https://github.com/neuphonic/neutts (`v2.1.0`)
- **Licence**: **NeuTTS Open License v1.1** (full text in [`LICENSE`](LICENSE))
  - Free for research and non-commercial use, and for commercial use by entities below $1,000,000 USD annual revenue.

## 2. Third-Party Components Compiled into `NeuTTS.xcframework`

Each component retains its own licence (full texts are also embedded inside `NeuTTS.xcframework` under `licenses/`):

| Component | Source / Scope | Licence |
| --- | --- | --- |
| **ggml** | `third_party/ggml` (commit `d9fe7bff3d2bf4d077e25c654486d02c321734aa`) with Neuphonic additions in `src/runtime/ggml` | MIT |
| **llamafile matrix multiplication** | Copyright 2024 Mozilla Foundation (inside `ggml-cpu/llamafile`) | MIT |
| **YaRN rotary-embedding code** | Copyright (c) 2023 Jeffrey Quesnelle and Bowen Peng (inside `ggml-cpu/ops.cpp`) | MIT |
| **Unicode tables, pre-tokenizer & BPE tokenizer** | Adapted from `llama.cpp` | MIT |
| **Unigram tokenizer** | Adapted from SentencePiece (Copyright 2016 Google Inc.) | Apache 2.0 |
| **Arm Optimized Routines (`exp`, `sin`)** | `src/runtime/models/minitts/vmath.h` | MIT |
| **ICU 78.3 (trimmed static build)** | Built from official Unicode ICU 78.3 sources (~0.8 MB data) | Unicode License v3 |
| **jieba (C++ port & dictionary data)** | `zh_g2p.cpp` + `neutts-data/zh_g2p.bin` | MIT |
| **pypinyin & pypinyin-dict (`large_pinyin`)** | `zh_g2p.cpp` + `neutts-data/zh_g2p.bin` | MIT |

> Note: Open JTalk 1.11 / MeCab (BSD 3-Clause) and KleidiAI (Apache 2.0, Android-only) are **not** compiled into this Apple XCFramework (`-DNEUTTS_JAPANESE=OFF`).

## 3. Bundled Stock Chinese Voices (`Resources/Voices/`)

The pre-encoded `.mtv` voice files and their reference transcripts in `Resources/Voices/` come from `neuphonic/neutts` `v2.1.0`:

| Voice | File | Gender | Duration | Recording Source | Cleaning |
| --- | --- | --- | --- | --- | --- |
| `lin` | `lin.mtv` | Female (zh-Hans) | 3.76 s | FLEURS `cmn_hans_cn`, dev, recording `17026845897337153619` | NVIDIA NemotronLabs RE-USE (OpenMDW 1.1) |
| `jun` | `jun.mtv` | Male (zh-Hans) | 3.28 s | FLEURS `cmn_hans_cn`, test, recording `3985004303504002085` | NVIDIA NemotronLabs RE-USE (OpenMDW 1.1) |
| `wei` | `wei.mtv` | Male (zh-Hans) | 3.44 s | FLEURS `cmn_hans_cn`, train, recording `12644417971489582797` | None |

- **FLEURS** (Conneau et al., 2022, Google): [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/) (`https://huggingface.co/datasets/google/fleurs`).
- **FLoRes transcripts** (`voices.json`, Meta, as provided in FLEURS): [CC BY-SA 4.0](https://creativecommons.org/licenses/by-sa/4.0/) (`https://github.com/facebookresearch/flores`).

## 4. Runtime Model Weights (Downloaded Separately at Runtime)

When `neutts-backbone-q8_0.gguf` and `neutts-decoder-q8_0.gguf` from `neuphonic/neutts-mini-1` are loaded at runtime:
- Model weights are under **NeuTTS Open License v1.1**.
- Parts derived from **Qwen3-TTS** (Copyright 2026 Alibaba Cloud: 12 Hz quantizer output projections in decoder, and text tokenizer vocabulary/merges in backbone for length limits) are under **Apache License 2.0** (`https://www.apache.org/licenses/LICENSE-2.0`).
