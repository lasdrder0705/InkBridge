#!/usr/bin/env python3
"""
墨页（InkBridge）Mac 浏览器版「墨页 Studio」本地服务（零第三方依赖，仅使用 Python 3 标准库）。

核心能力：
  1. 静态托管 web-preview/、design/、vendor/（默认监听 127.0.0.1:8765，支持 --port）
  2. GET /api/courses：自动扫描本地 scratch 教学课件目录并置顶重点数学交互课件，同时合并已上传/导入课件
  3. POST /api/courses/open-path & POST /api/courses/upload & POST /api/push：支持打开任意本机路径或上传/推送 .html / .zip / .pdf
  4. GET /course-file/<encoded_relpath>：同源提供本地 HTML 课件及同目录全部静态资源（含视频 Range 流式支持），自动注入 InkHTMLBridge.js，彻底消除 iframe 跨域限制
  5. POST /api/ai-proxy：服务端代理转发 AI Vision 请求（OpenAI / Gemini / Anthropic 兼容协议），彻底解决浏览器 CORS 问题
  6. POST /api/push-to-ipad：复用 push_to_ipad.py 逻辑，一键将浏览器版中测好的课件推送到 iPad
  7. GET/POST/PUT/DELETE /api/storage/*：在 .studio-data/ 本地原子化持久化笔记列表、主题分隔线、各章节笔迹/胶带数据与设置
"""

from __future__ import annotations

import argparse
import hashlib
import html as html_lib
import json
import mimetypes
import os
import posixpath
import re
import shutil
import sys
import tempfile
import threading
import time
import urllib.error
import urllib.parse
import urllib.request
import uuid
import webbrowser
import zipfile
from email.parser import BytesParser
from email.policy import default as email_default_policy
from http import HTTPStatus
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from typing import Any

# 将 tools/ 加入模块搜索路径以直接复用 push_to_ipad.py
TOOLS_DIR = Path(__file__).resolve().parent
PROJECT_ROOT = TOOLS_DIR.parent
DEFAULT_SCRATCH_ROOT = PROJECT_ROOT.parent
DEFAULT_DATA_DIR = PROJECT_ROOT / ".studio-data"

if str(TOOLS_DIR) not in sys.path:
    sys.path.insert(0, str(TOOLS_DIR))
sys.dont_write_bytecode = True

import push_to_ipad  # noqa: E402

# 补充标准 MIME 类型，确保前端 ES Module / 字体 / 矢量图正确解析
mimetypes.init()
EXTRA_MIME_TYPES = {
    ".js": "application/javascript; charset=utf-8",
    ".mjs": "application/javascript; charset=utf-8",
    ".css": "text/css; charset=utf-8",
    ".html": "text/html; charset=utf-8",
    ".htm": "text/html; charset=utf-8",
    ".json": "application/json; charset=utf-8",
    ".svg": "image/svg+xml",
    ".woff": "font/woff",
    ".woff2": "font/woff2",
    ".ttf": "font/ttf",
    ".otf": "font/otf",
    ".webp": "image/webp",
    ".png": "image/png",
    ".jpg": "image/jpeg",
    ".jpeg": "image/jpeg",
    ".gif": "image/gif",
    ".pdf": "application/pdf",
    ".mp4": "video/mp4",
    ".webm": "video/webm",
    ".wasm": "application/wasm",
}

# 扫描 scratch 课件时的置顶规则（越靠前优先级越高）
PINNED_COURSE_RULES = (
    "interactive-math-q18-q19/index.html",
    "grade7_ch1_parallel_lines/相交线与平行线_90分钟教材同步教学课件.html",
)

COURSE_KEYWORDS = (
    "课件",
    "教学",
    "讲义",
    "压轴",
    "数学",
    "函数",
    "平行线",
    "三角",
    "几何",
    "试卷",
    "训练",
    "math",
    "course",
    "lesson",
    "quiz",
    "exam",
    "interactive",
)

SCAN_SKIP_DIRS = {
    "InkBridge",
    ".git",
    ".svn",
    ".hg",
    ".agent",
    ".agents",
    ".ppt_venv",
    ".venv",
    "venv",
    ".scratch",
    ".studio-data",
    "node_modules",
    "__pycache__",
    "__MACOSX",
    "_refs",
    "build",
    "dist",
    "DerivedData",
    "oxframe_explainer",
    "mathlens_video",
    "aigc_report_unzipped",
    "tests",
}

MAX_ZIP_EXTRACT_BYTES = 512 * 1024 * 1024  # 512 MB 防解压炸弹上限
MAX_UPLOAD_BYTES = 256 * 1024 * 1024       # 256 MB 单次上传上限

# 内置兜底 InkHTMLBridge.js（优先使用 Packages/InkBridgeKit 或 web-preview 中的真实版本）
FALLBACK_INK_HTML_BRIDGE_JS = r"""
(function () {
  if (window.__INKBRIDGE_HTML_BRIDGE_INSTALLED__) return;
  window.__INKBRIDGE_HTML_BRIDGE_INSTALLED__ = true;

  var activeContainer = null;
  var lastSceneKey = null;
  var rafPending = false;

  function normalizeKey(raw) {
    return String(raw || '')
      .trim()
      .toLowerCase()
      .replace(/\s+/g, '-')
      .replace(/[^\w\u4e00-\u9fff:/#.-]+/g, '')
      .slice(0, 140);
  }

  function isVisible(el) {
    if (!el || el.nodeType !== 1) return false;
    var style = window.getComputedStyle(el);
    if (style.display === 'none' || style.visibility === 'hidden' || parseFloat(style.opacity) === 0) {
      return false;
    }
    var rect = el.getBoundingClientRect();
    return rect.width > 0 && rect.height > 0;
  }

  function getContainerId(el) {
    if (!el || el === document || el === document.documentElement || el === document.body) {
      return 'window';
    }
    if (el.id) return '#' + el.id;
    var cls = typeof el.className === 'string' ? el.className.trim().split(/\s+/).filter(Boolean).slice(0, 2).join('.') : '';
    return el.tagName.toLowerCase() + (cls ? '.' + cls : '');
  }

  function findPrimaryScrollContainer() {
    if (activeContainer && document.contains(activeContainer) && isVisible(activeContainer)) {
      if (activeContainer.scrollHeight > activeContainer.clientHeight + 4 || activeContainer.scrollWidth > activeContainer.clientWidth + 4) {
        return activeContainer;
      }
    }
    var docEl = document.documentElement;
    if (docEl.scrollHeight > window.innerHeight + 8) {
      return null;
    }
    var candidates = document.querySelectorAll('[id*="scroll"], [class*="scroll"], [class*="stage"], main, article, section');
    var best = null;
    var bestArea = 0;
    for (var i = 0; i < candidates.length; i++) {
      var el = candidates[i];
      if (!isVisible(el)) continue;
      var st = window.getComputedStyle(el);
      var scrollableY = (st.overflowY === 'auto' || st.overflowY === 'scroll') && el.scrollHeight > el.clientHeight + 4;
      var scrollableX = (st.overflowX === 'auto' || st.overflowX === 'scroll') && el.scrollWidth > el.clientWidth + 4;
      if (scrollableY || scrollableX) {
        var r = el.getBoundingClientRect();
        var area = r.width * r.height;
        if (area > bestArea) {
          bestArea = area;
          best = el;
        }
      }
    }
    return best;
  }

  function detectSceneKey() {
    if (window.InkBridge && typeof window.InkBridge.currentSceneId === 'string' && window.InkBridge.currentSceneId.trim()) {
      return 'api:' + normalizeKey(window.InkBridge.currentSceneId);
    }

    var parts = [];
    if (window.location.hash && window.location.hash.length > 1) {
      parts.push('hash:' + normalizeKey(window.location.hash.slice(1)));
    }

    var activeSelectors = [
      '[role="tab"][aria-selected="true"]',
      '[aria-selected="true"]',
      '[aria-current="page"]',
      '[aria-current="step"]',
      '[aria-current="true"]',
      'nav .is-active',
      'nav .active',
      'nav .current',
      '.nav-tab-btn.is-active',
      '.nav-tab-btn.active',
      '.section-nav.current [aria-current]',
      '.section-nav.current',
      'button.is-active[aria-pressed="true"]',
      'button.active[aria-pressed="true"]'
    ];

    for (var i = 0; i < activeSelectors.length; i++) {
      var nodes = document.querySelectorAll(activeSelectors[i]);
      for (var j = 0; j < nodes.length; j++) {
        var n = nodes[j];
        if (!isVisible(n)) continue;
        var token = n.id || n.getAttribute('data-scene') || n.getAttribute('data-index') || n.getAttribute('data-section') || (n.textContent || '').trim().slice(0, 48);
        if (token) {
          parts.push('nav:' + normalizeKey(token));
          break;
        }
      }
      if (parts.length >= 2) break;
    }

    var stageNodes = document.querySelectorAll('article.stage, section.stage, [data-scene-id], main h1, main h2, .stage-section-title, h1, h2');
    for (var k = 0; k < stageNodes.length; k++) {
      var h = stageNodes[k];
      if (!isVisible(h)) continue;
      var label = h.getAttribute('data-scene-id') || h.id || (h.textContent || '').trim().slice(0, 60);
      if (label) {
        parts.push('heading:' + normalizeKey(label));
        break;
      }
    }

    return parts.length ? parts.join('|') : 'scene:default';
  }

  function postBridgeMessage(payload) {
    try {
      if (window.webkit && window.webkit.messageHandlers) {
        if (window.webkit.messageHandlers.inkBridge && typeof window.webkit.messageHandlers.inkBridge.postMessage === 'function') {
          window.webkit.messageHandlers.inkBridge.postMessage(payload);
        }
      }
    } catch (_) {}

    try {
      var envelope = Object.assign({ source: 'InkHTMLBridge' }, payload);
      if (window.parent && window.parent !== window) {
        window.parent.postMessage(envelope, '*');
      }
    } catch (_) {}

    try {
      window.dispatchEvent(new CustomEvent('inkbridge:message', { detail: payload }));
    } catch (_) {}
  }

  function buildMetrics(container) {
    var zoom = (window.visualViewport && window.visualViewport.scale) || 1;
    if (container && container !== document && container !== document.documentElement && container !== document.body) {
      var rect = container.getBoundingClientRect();
      return {
        scrollX: container.scrollLeft || 0,
        scrollY: container.scrollTop || 0,
        containerId: getContainerId(container),
        containerRect: { x: rect.left, y: rect.top, width: rect.width, height: rect.height },
        contentWidth: container.scrollWidth || rect.width,
        contentHeight: container.scrollHeight || rect.height,
        isDocumentScroll: false,
        viewportWidth: window.innerWidth,
        viewportHeight: window.innerHeight,
        zoom: zoom
      };
    }
    var docEl = document.documentElement;
    return {
      scrollX: window.scrollX || docEl.scrollLeft || 0,
      scrollY: window.scrollY || docEl.scrollTop || 0,
      containerId: 'document',
      containerRect: { x: 0, y: 0, width: window.innerWidth, height: window.innerHeight },
      contentWidth: Math.max(docEl.scrollWidth, document.body ? document.body.scrollWidth : 0),
      contentHeight: Math.max(docEl.scrollHeight, document.body ? document.body.scrollHeight : 0),
      isDocumentScroll: true,
      viewportWidth: window.innerWidth,
      viewportHeight: window.innerHeight,
      zoom: zoom
    };
  }

  function emitScroll(container) {
    var metrics = buildMetrics(container || findPrimaryScrollContainer());
    postBridgeMessage({
      type: 'scroll',
      sceneKey: lastSceneKey || detectSceneKey(),
      sceneTitle: document.title || '',
      sceneSource: 'fallback',
      viewport: metrics,
      timestampMs: Date.now()
    });
  }

  function emitSceneIfChanged(force) {
    var nextKey = detectSceneKey();
    if (force || nextKey !== lastSceneKey) {
      lastSceneKey = nextKey;
      var metrics = buildMetrics(findPrimaryScrollContainer());
      postBridgeMessage({
        type: 'sceneChange',
        sceneKey: nextKey,
        sceneTitle: document.title || '',
        sceneSource: 'activeNavigation',
        viewport: metrics,
        timestampMs: Date.now()
      });
    }
  }

  function scheduleScrollReport(target) {
    if (target && target.nodeType === 1 && target !== document.documentElement && target !== document.body) {
      activeContainer = target;
    }
    if (rafPending) return;
    rafPending = true;
    window.requestAnimationFrame(function () {
      rafPending = false;
      emitScroll(activeContainer || findPrimaryScrollContainer());
    });
  }

  document.addEventListener('scroll', function (evt) {
    var target = evt.target;
    if (target === document || target === document.documentElement || target === document.body) {
      activeContainer = null;
      scheduleScrollReport(null);
    } else if (target && target.nodeType === 1) {
      scheduleScrollReport(target);
    }
  }, true);

  window.addEventListener('scroll', function () {
    activeContainer = null;
    scheduleScrollReport(null);
  }, { passive: true });

  window.addEventListener('resize', function () {
    scheduleScrollReport(activeContainer);
  }, { passive: true });

  window.addEventListener('hashchange', function () {
    emitSceneIfChanged(false);
    scheduleScrollReport(findPrimaryScrollContainer());
  });

  document.addEventListener('click', function () {
    window.setTimeout(function () {
      emitSceneIfChanged(false);
      scheduleScrollReport(findPrimaryScrollContainer());
    }, 40);
  }, true);

  if (typeof MutationObserver !== 'undefined') {
    var obsTimer = null;
    var observer = new MutationObserver(function () {
      if (obsTimer) return;
      obsTimer = window.setTimeout(function () {
        obsTimer = null;
        emitSceneIfChanged(false);
      }, 60);
    });
    if (document.documentElement) {
      observer.observe(document.documentElement, {
        subtree: true,
        childList: true,
        attributes: true,
        attributeFilter: ['class', 'aria-selected', 'aria-current', 'aria-pressed', 'style', 'hidden']
      });
    }
  }

  function boot() {
    emitSceneIfChanged(true);
    emitScroll(findPrimaryScrollContainer());
    postBridgeMessage({
      type: 'ready',
      sceneKey: lastSceneKey,
      sceneTitle: document.title || '',
      sceneSource: 'fallback',
      viewport: buildMetrics(findPrimaryScrollContainer()),
      timestampMs: Date.now()
    });
  }

  if (document.readyState === 'loading') {
    document.addEventListener('DOMContentLoaded', boot, { once: true });
  } else {
    boot();
  }
})();
"""


def guess_mime_type(path: Path) -> str:
    ext = path.suffix.lower()
    if ext in EXTRA_MIME_TYPES:
        return EXTRA_MIME_TYPES[ext]
    guessed, _ = mimetypes.guess_type(str(path))
    return guessed or "application/octet-stream"


def safe_resolve_under(base_dir: Path, rel_parts: str) -> Path | None:
    """安全解析相对路径，严格阻止 ../ 路径穿越与软链接逃逸。"""
    if "\x00" in rel_parts:
        return None
    norm = posixpath.normpath("/" + rel_parts.replace("\\", "/")).lstrip("/")
    if norm.startswith("..") or "/../" in f"/{norm}/":
        return None
    base_resolved = base_dir.resolve()
    candidate = (base_resolved / norm).resolve()
    try:
        candidate.relative_to(base_resolved)
    except ValueError:
        return None
    return candidate


def extract_swift_bridge_source(swift_path: Path) -> str | None:
    """从 InkHTMLBridgeScript.swift 中提取 Swift 多行字符串字面量（支持 #\"\"\"...\"\"\"# 与 \"\"\"...\"\"\"）。"""
    if not swift_path.is_file():
        return None
    text = swift_path.read_text(encoding="utf-8", errors="replace")
    # 优先匹配原始多行字符串 #"""..."""#（支持任意个 #）
    for hashes in ("###", "##", "#"):
        pattern = re.compile(
            r"(?:public\s+|internal\s+)?static\s+let\s+source\s*(?::\s*String\s*)?=\s*"
            + re.escape(hashes)
            + r'"""\r?\n(.*?)\r?\n[ \t]*"""'
            + re.escape(hashes),
            re.DOTALL,
        )
        m = pattern.search(text)
        if m:
            return m.group(1)

    # 匹配普通多行字符串 """..."""（含常见转义还原）
    m = re.search(
        r'(?:public\s+|internal\s+)?static\s+let\s+source\s*(?::\s*String\s*)?=\s*"""\r?\n(.*?)\r?\n[ \t]*"""',
        text,
        re.DOTALL,
    )
    if m:
        raw = m.group(1)
        # 还原常见 Swift 字符串转义
        raw = raw.replace(r"\\", "\\").replace(r'\"', '"').replace(r"\n", "\n").replace(r"\t", "\t")
        return raw
    return None


def resolve_bridge_script(project_root: Path) -> tuple[str, str]:
    """按优先级定位真实 InkHTMLBridge.js，返回 (js_source, source_label)。"""
    candidates = [
        project_root / "Packages" / "InkBridgeKit" / "InkHTMLBridge.js",
        project_root / "web-preview" / "InkHTMLBridge.js",
        project_root / "web-preview" / "js" / "InkHTMLBridge.js",
        project_root / "Packages" / "InkBridgeKit" / "Sources" / "InkBridgeKit" / "Resources" / "InkHTMLBridge.js",
    ]
    for path in candidates:
        if path.is_file():
            return path.read_text(encoding="utf-8"), str(path.relative_to(project_root))

    swift_file = project_root / "Packages" / "InkBridgeKit" / "Sources" / "InkBridgeKit" / "HTMLAnchor" / "InkHTMLBridgeScript.swift"
    extracted = extract_swift_bridge_source(swift_file)
    if extracted and len(extracted.strip()) > 60:
        return extracted, str(swift_file.relative_to(project_root))

    return FALLBACK_INK_HTML_BRIDGE_JS, "builtin-fallback"


def inject_bridge_into_html(html_bytes: bytes, bridge_url: str = "/bridge/InkHTMLBridge.js") -> bytes:
    """无侵入式在 HTML 文档中注入同源 InkHTMLBridge.js 脚本。"""
    text = html_bytes.decode("utf-8", errors="replace")
    if 'data-inkbridge-injected="1"' in text or bridge_url in text:
        return text.encode("utf-8")

    tag = f'\n<script src="{bridge_url}" data-inkbridge-injected="1"></script>\n'
    lower = text.lower()
    body_close = lower.rfind("</body>")
    if body_close != -1:
        injected = text[:body_close] + tag + text[body_close:]
    else:
        html_close = lower.rfind("</html>")
        if html_close != -1:
            injected = text[:html_close] + tag + text[html_close:]
        else:
            injected = text + tag
    return injected.encode("utf-8")


def parse_multipart_form(body: bytes, content_type: str) -> tuple[dict[str, str], dict[str, dict[str, Any]]]:
    """零依赖解析 multipart/form-data（兼容 Python 3.12+，不使用已弃用/移除的 cgi 模块）。"""
    header_block = f"Content-Type: {content_type}\r\nMIME-Version: 1.0\r\n\r\n".encode("latin-1")
    msg = BytesParser(policy=email_default_policy).parsebytes(header_block + body)
    fields: dict[str, str] = {}
    files: dict[str, dict[str, Any]] = {}

    if not msg.is_multipart():
        return fields, files

    for part in msg.iter_parts():
        disp = part.get_content_disposition()
        if disp != "form-data":
            continue
        name = part.get_param("name", header="content-disposition")
        if not name:
            continue
        filename = part.get_filename()
        payload = part.get_payload(decode=True) or b""
        if filename is not None:
            # 清理可能的路径前缀
            clean_name = Path(filename.replace("\\", "/")).name
            files[name] = {
                "filename": clean_name or "upload.bin",
                "content_type": part.get_content_type(),
                "data": payload,
            }
        else:
            fields[name] = payload.decode("utf-8", errors="replace")
    return fields, files


class StorageConflictError(Exception):
    """当 PUT/POST /api/storage/<key> 携带的 X-InkBridge-Base-Rev 落后于磁盘现有 _rev 时抛出。"""

    def __init__(self, *, key: str, base_rev: int, current_rev: int, current_data: Any) -> None:
        super().__init__(f"存储版本冲突：键「{key}」当前版本为 {current_rev}，请求基线版本为 {base_rev}")
        self.key = key
        self.base_rev = base_rev
        self.current_rev = current_rev
        self.current_data = current_data


def _encode_storage_segment(seg: str) -> str:
    """将存储键单段无损可逆编码为安全文件名段（保留点号，不丢失后缀区分）。"""
    out: list[str] = []
    for idx, ch in enumerate(seg):
        code = ord(ch)
        if idx == 0 and ch == ".":
            out.append("%2E")
        elif code < 0x20 or ch in '%/\\:*?"<>|':
            out.append(f"%{code:02X}")
        else:
            out.append(ch)
    return "".join(out)


def _decode_storage_segment(encoded_seg: str) -> str:
    return urllib.parse.unquote(encoded_seg)


class InvalidCoursewareEntryError(ValueError):
    """当显式传入的 entry 或 ZIP 内 inkbridge-manifest.json 指定的入口 HTML 无效或不存在时抛出（HTTP 422）。"""


def _validate_relative_entry_parts(candidate_rel: str) -> list[str]:
    raw = (candidate_rel or "").replace("\\", "/").strip()
    if not raw or "\x00" in raw:
        raise InvalidCoursewareEntryError(f"入口路径为空或包含非法字符：{candidate_rel!r}")
    if raw.startswith("/") or (len(raw) >= 2 and raw[1] == ":"):
        raise InvalidCoursewareEntryError(f"非法的绝对入口路径：{candidate_rel}")
    parts = [p for p in raw.split("/") if p not in ("", ".")]
    if not parts or any(p == ".." for p in parts):
        raise InvalidCoursewareEntryError(f"非法的入口路径穿越：{candidate_rel}")
    return parts


def _single_top_level_dir(dest_resolved: Path) -> Path | None:
    """若解压根目录中仅存在一个有效顶层子目录（如 pack/），返回该目录路径。"""
    top_entries = [p for p in dest_resolved.iterdir() if p.name != "__MACOSX" and not p.name.startswith(".")]
    if len(top_entries) == 1 and top_entries[0].is_dir() and not top_entries[0].is_symlink():
        return top_entries[0]
    return None


def _resolve_entry_relative_to(base_dir: Path, root_boundary: Path, parts: list[str], raw_label: str) -> Path | None:
    candidate = base_dir / Path(*parts)
    if candidate.is_symlink():
        raise InvalidCoursewareEntryError(f"不允许使用软链接作为入口文件：{raw_label}")
    resolved = candidate.resolve()
    try:
        resolved.relative_to(root_boundary)
    except ValueError as exc:
        raise InvalidCoursewareEntryError(f"入口文件越界：{raw_label}") from exc
    if resolved.is_file():
        if resolved.suffix.lower() not in {".html", ".htm"}:
            raise InvalidCoursewareEntryError(f"指定的入口文件不是 HTML：{raw_label}")
        return resolved
    return None


def _resolve_explicit_entry_in_dir(
    dest_dir: Path,
    candidate_rel: str | None,
    *,
    base_dir: Path | None = None,
    strict: bool = True,
) -> Path | None:
    """在解压目录内安全解析显式指定的 HTML 入口相对路径，严格防路径穿越与软链接逃逸；strict=True 时找不到直接报错不回退猜测。"""
    if candidate_rel is None:
        return None
    parts = _validate_relative_entry_parts(candidate_rel)
    dest_resolved = dest_dir.resolve()

    search_bases: list[Path] = []
    if base_dir is not None:
        search_bases.append(base_dir.resolve())
        if base_dir.resolve() != dest_resolved:
            search_bases.append(dest_resolved)
    else:
        search_bases.append(dest_resolved)
        single_dir = _single_top_level_dir(dest_resolved)
        if single_dir is not None:
            search_bases.append(single_dir)

    for b in search_bases:
        found = _resolve_entry_relative_to(b, dest_resolved, parts, candidate_rel)
        if found is not None:
            return found

    if strict:
        raise InvalidCoursewareEntryError(f"指定的入口 HTML 文件不存在：{candidate_rel}")
    return None


def _locate_manifest_entry(dest_dir: Path) -> tuple[Path, str] | None:
    """
    在解压根目录或唯一顶层子目录中查找 inkbridge-manifest.json。
    若清单存在但 JSON 损坏或声明了无效的入口字段，立即抛 InvalidCoursewareEntryError 阻止静默回退猜测。
    """
    dest_resolved = dest_dir.resolve()
    candidates = [dest_resolved / push_to_ipad.MANIFEST_FILENAME]
    single_dir = _single_top_level_dir(dest_resolved)
    if single_dir is not None:
        candidates.append(single_dir / push_to_ipad.MANIFEST_FILENAME)

    for manifest_file in candidates:
        if manifest_file.is_symlink() or not manifest_file.is_file():
            continue
        try:
            manifest_file.resolve().relative_to(dest_resolved)
        except ValueError:
            continue
        try:
            data = json.loads(manifest_file.read_text(encoding="utf-8"))
        except (OSError, json.JSONDecodeError) as exc:
            raise InvalidCoursewareEntryError(f"课件清单 {push_to_ipad.MANIFEST_FILENAME} 解析失败：{exc}") from exc
        if not isinstance(data, dict):
            raise InvalidCoursewareEntryError(f"课件清单 {push_to_ipad.MANIFEST_FILENAME} 根节点必须为 JSON 对象。")
        has_entry_key = "entryRelativePath" in data or "entry" in data
        if not has_entry_key:
            return None
        val = data.get("entryRelativePath") if "entryRelativePath" in data else data.get("entry")
        if not isinstance(val, str) or not val.strip():
            raise InvalidCoursewareEntryError(f"课件清单 {push_to_ipad.MANIFEST_FILENAME} 中的入口路径为空或非字符串。")
        return manifest_file.parent.resolve(), val.strip()
    return None


def safe_extract_zip(zip_path: Path, dest_dir: Path, *, preferred_entry: str | None = None) -> Path | None:
    """安全解压 ZIP 到目标目录（严防 Zip-Slip ../ 穿越、绝对路径、符号链接与解压炸弹），按显式入口 -> manifest -> 旧包猜测定位入口 HTML。"""
    dest_dir.mkdir(parents=True, exist_ok=True)
    dest_resolved = dest_dir.resolve()
    total_size = 0

    with zipfile.ZipFile(zip_path, "r") as zf:
        for info in zf.infolist():
            raw_name = info.filename.replace("\\", "/")
            if not raw_name or raw_name.endswith("/"):
                continue
            parts = [p for p in raw_name.split("/") if p not in ("", ".")]
            if not parts:
                continue
            # 拦截路径穿越和绝对路径
            if raw_name.startswith("/") or any(p == ".." for p in parts) or (len(parts[0]) >= 2 and parts[0][1] == ":"):
                raise ValueError(f"ZIP 包含非法路径穿越条目：{info.filename}")
            # 跳过 macOS 垃圾元数据
            if any(p == "__MACOSX" or p == ".DS_Store" or p.startswith("._") for p in parts):
                continue
            # 拒绝软链接（Unix mode S_IFLNK = 0o120000）
            unix_mode = (info.external_attr >> 16) & 0o170000
            if unix_mode == 0o120000:
                continue

            total_size += info.file_size
            if total_size > MAX_ZIP_EXTRACT_BYTES:
                raise ValueError("ZIP 解压后总大小超过安全上限（512 MB）。")

            target_file = (dest_resolved / Path(*parts)).resolve()
            try:
                target_file.relative_to(dest_resolved)
            except ValueError as exc:
                raise ValueError(f"ZIP 条目越界：{info.filename}") from exc

            target_file.parent.mkdir(parents=True, exist_ok=True)
            with zf.open(info, "r") as src_f, open(target_file, "wb") as dst_f:
                shutil.copyfileobj(src_f, dst_f)

    # 入口解析优先级：
    #   1. 请求显式传入的 preferred_entry（无效则直接报错，绝不静默猜测）
    #   2. ZIP 内（根目录或唯一顶层目录）inkbridge-manifest.json（相对清单所在目录解析；无效则直接报错）
    #   3. 仅当无任何显式入口与清单时，回退至旧包自动猜测
    if preferred_entry is not None and preferred_entry.strip():
        return _resolve_explicit_entry_in_dir(dest_resolved, preferred_entry.strip(), strict=True)

    manifest_info = _locate_manifest_entry(dest_resolved)
    if manifest_info is not None:
        manifest_dir, manifest_entry = manifest_info
        return _resolve_explicit_entry_in_dir(dest_resolved, manifest_entry, base_dir=manifest_dir, strict=True)

    return push_to_ipad.find_entry_html_in_dir(dest_resolved)


class StudioContext:
    """浏览器版「墨页 Studio」状态管理器（线程安全、原子落盘）。"""

    def __init__(
        self,
        *,
        project_root: Path = PROJECT_ROOT,
        scratch_root: Path = DEFAULT_SCRATCH_ROOT,
        data_dir: Path = DEFAULT_DATA_DIR,
        host: str = "127.0.0.1",
        port: int = 8765,
    ) -> None:
        self.project_root = project_root.resolve()
        self.scratch_root = scratch_root.resolve()
        self.data_dir = data_dir.resolve()
        self.host = host
        self.port = port

        self.storage_dir = self.data_dir / "storage"
        self.courses_dir = self.data_dir / "courses"
        self.manifest_path = self.courses_dir / "manifest.json"
        self.ext_paths_path = self.data_dir / "registered_paths.json"
        self.hidden_courses_path = self.data_dir / "hidden_courses.json"
        self.storage_long_keys_path = self.data_dir / "storage_long_keys.json"

        self.storage_dir.mkdir(parents=True, exist_ok=True)
        self.courses_dir.mkdir(parents=True, exist_ok=True)

        # 独立细粒度 RLock；_cache_lock 始终作为叶锁，杜绝死锁并保证并发写临界区完整
        self._manifest_lock = threading.RLock()
        self._ext_lock = threading.RLock()
        self._hidden_lock = threading.RLock()
        self._storage_lock = threading.RLock()
        self._cache_lock = threading.RLock()
        self._lock = self._cache_lock
        self._title_cache: dict[str, tuple[float, int, str]] = {}
        self._scan_cache: tuple[float, list[dict[str, Any]]] | None = None

    def _invalidate_scan_cache(self) -> None:
        with self._cache_lock:
            self._scan_cache = None

    def _read_json_file(self, path: Path, default: Any) -> Any:
        if not path.is_file():
            return default
        try:
            return json.loads(path.read_text(encoding="utf-8"))
        except (OSError, json.JSONDecodeError):
            return default

    def _atomic_write_bytes(self, path: Path, data: bytes) -> None:
        path.parent.mkdir(parents=True, exist_ok=True)
        fd, tmp_name = tempfile.mkstemp(prefix=".tmp_", dir=str(path.parent))
        try:
            with os.fdopen(fd, "wb") as f:
                f.write(data)
                f.flush()
                os.fsync(f.fileno())
            os.replace(tmp_name, path)
        except Exception:
            try:
                os.unlink(tmp_name)
            except OSError:
                pass
            raise

    def _atomic_write_json(self, path: Path, payload: Any) -> None:
        encoded = json.dumps(payload, ensure_ascii=False, indent=2).encode("utf-8")
        self._atomic_write_bytes(path, encoded)

    # ---------- Storage API（无损可逆键编码 + 可选乐观版本锁） ----------

    def _load_long_key_map(self) -> dict[str, str]:
        data = self._read_json_file(self.storage_long_keys_path, {})
        return data if isinstance(data, dict) else {}

    def _save_long_key_map(self, mapping: dict[str, str]) -> None:
        self._atomic_write_json(self.storage_long_keys_path, mapping)

    def _resolve_storage_path(self, key: str, *, record_long: bool = False) -> tuple[str, Path]:
        raw = urllib.parse.unquote(key).strip("/")
        if not raw or "\x00" in raw:
            raise ValueError("存储键名不能为空或包含非法字符。")
        segments = raw.split("/")
        encoded_segments: list[str] = []
        long_map_dirty = False
        long_map: dict[str, str] | None = None

        for seg in segments:
            if not seg or seg in (".", "..") or "\\" in seg:
                raise ValueError(f"非法的存储键路径段：{seg}")
            encoded = _encode_storage_segment(seg)
            if len(encoded.encode("utf-8")) > 210:
                token = "__lk_" + hashlib.sha256(seg.encode("utf-8")).hexdigest()[:32]
                if record_long:
                    if long_map is None:
                        long_map = self._load_long_key_map()
                    if long_map.get(token) != seg:
                        long_map[token] = seg
                        long_map_dirty = True
                encoded = token
            encoded_segments.append(encoded)

        if long_map_dirty and long_map is not None:
            self._save_long_key_map(long_map)

        normalized_key = "/".join(segments)
        # 绝不使用 with_suffix(".json")，而是直接追加 ".json"，彻底避免 scene.1 与 scene.2 冲突
        parent = self.storage_dir.joinpath(*encoded_segments[:-1]) if len(encoded_segments) > 1 else self.storage_dir
        file_path = parent / f"{encoded_segments[-1]}.json"

        resolved = file_path.resolve()
        resolved.relative_to(self.storage_dir.resolve())
        return normalized_key, resolved

    def list_storage_keys(self) -> list[dict[str, Any]]:
        with self._storage_lock:
            long_map = self._load_long_key_map()
            items: list[dict[str, Any]] = []
            for p in sorted(self.storage_dir.rglob("*.json")):
                if p.name.startswith(".tmp_"):
                    continue
                rel_posix = p.relative_to(self.storage_dir).as_posix()
                if not rel_posix.endswith(".json"):
                    continue
                without_ext = rel_posix[:-5]
                decoded_parts: list[str] = []
                for seg in without_ext.split("/"):
                    if seg in long_map:
                        decoded_parts.append(long_map[seg])
                    else:
                        decoded_parts.append(_decode_storage_segment(seg))
                st = p.stat()
                items.append({
                    "key": "/".join(decoded_parts),
                    "size": st.st_size,
                    "updatedAt": int(st.st_mtime),
                })
            return items

    def get_storage(self, key: str) -> tuple[bool, bytes | None, str]:
        with self._storage_lock:
            _, path = self._resolve_storage_path(key, record_long=False)
            if not path.is_file():
                return False, None, "application/json; charset=utf-8"
            raw = path.read_bytes()
            return True, raw, "application/json; charset=utf-8"

    def put_storage(
        self, key: str, raw_body: bytes, *, base_rev: int | None = None, require_json: bool = False
    ) -> dict[str, Any]:
        with self._storage_lock:
            norm_key, path = self._resolve_storage_path(key, record_long=True)
            if base_rev is not None and path.is_file():
                try:
                    existing_obj = json.loads(path.read_text(encoding="utf-8"))
                except (OSError, json.JSONDecodeError):
                    existing_obj = None
                if isinstance(existing_obj, dict):
                    existing_rev = existing_obj.get("_rev")
                    if isinstance(existing_rev, int) and not isinstance(existing_rev, bool) and existing_rev > base_rev:
                        raise StorageConflictError(
                            key=norm_key,
                            base_rev=base_rev,
                            current_rev=existing_rev,
                            current_data=existing_obj,
                        )

            # 笔记和书架只能保存有效的 JSON 对象。截断的 JSON 不能降级成纯文本覆盖旧正文。
            document_key = norm_key == "library" or norm_key.startswith("note_")
            text = raw_body.decode("utf-8")
            try:
                parsed = json.loads(text)
            except json.JSONDecodeError as exc:
                if document_key or require_json:
                    raise ValueError("保存内容不是完整的 JSON，原数据未修改。") from exc
                parsed = {"raw": text}
            if document_key and not isinstance(parsed, dict):
                raise ValueError("笔记或书架内容应为 JSON 对象，原数据未修改。")
            to_write = json.dumps(parsed, ensure_ascii=False, indent=2, allow_nan=False).encode("utf-8")
            self._atomic_write_bytes(path, to_write)
            result: dict[str, Any] = {
                "ok": True,
                "key": norm_key,
                "bytes": len(to_write),
                "updatedAt": int(time.time()),
            }
            if isinstance(parsed, dict) and isinstance(parsed.get("_rev"), int) and not isinstance(parsed.get("_rev"), bool):
                result["rev"] = parsed["_rev"]
            return result

    def delete_storage(self, key: str) -> dict[str, Any]:
        with self._storage_lock:
            norm_key, path = self._resolve_storage_path(key, record_long=False)
            existed = path.is_file()
            if existed:
                path.unlink(missing_ok=True)
            return {"ok": True, "key": norm_key, "deleted": existed}

    # ---------- Courses & External Path Registry ----------

    def _get_cached_title(self, html_path: Path) -> str:
        try:
            st = html_path.stat()
        except OSError:
            return html_path.stem
        cache_key = str(html_path)
        with self._cache_lock:
            cached = self._title_cache.get(cache_key)
            if cached and cached[0] == st.st_mtime and cached[1] == st.st_size:
                return cached[2]
        title = push_to_ipad.extract_html_title(html_path) or html_path.stem
        with self._cache_lock:
            self._title_cache[cache_key] = (st.st_mtime, st.st_size, title)
        return title

    def _load_manifest(self) -> list[dict[str, Any]]:
        with self._manifest_lock:
            data = self._read_json_file(self.manifest_path, [])
            return data if isinstance(data, list) else []

    def _save_manifest(self, entries: list[dict[str, Any]]) -> None:
        with self._manifest_lock:
            self._atomic_write_json(self.manifest_path, entries)
        self._invalidate_scan_cache()

    def _load_ext_registry(self) -> dict[str, Any]:
        """加载外部目录别名与独立入口登记表（兼容迁移旧版 alias->entry 格式至 v2 格式）。"""
        with self._ext_lock:
            data = self._read_json_file(self.ext_paths_path, None)
            if not isinstance(data, dict):
                return {"version": 2, "aliases": {}, "entries": {}}
            if data.get("version") == 2 and isinstance(data.get("aliases"), dict) and isinstance(data.get("entries"), dict):
                return {
                    "version": 2,
                    "aliases": dict(data["aliases"]),
                    "entries": dict(data["entries"]),
                }
            # 兼容旧版 {alias_id: course_info} 结构
            aliases: dict[str, str] = {}
            entries: dict[str, dict[str, Any]] = {}
            for alias_id, rec in data.items():
                if not isinstance(rec, dict) or not rec.get("rootDir"):
                    continue
                aliases[str(alias_id)] = str(rec["rootDir"])
                cid = str(rec.get("id") or f"ext:{alias_id}:{hashlib.sha1(str(rec.get('entryRel', '')).encode('utf-8')).hexdigest()[:8]}")
                entries[cid] = rec
            return {"version": 2, "aliases": aliases, "entries": entries}

    def _save_ext_registry(self, reg: dict[str, Any]) -> None:
        with self._ext_lock:
            self._atomic_write_json(self.ext_paths_path, reg)
        self._invalidate_scan_cache()

    def _load_hidden_courses(self) -> dict[str, list[str]]:
        with self._hidden_lock:
            data = self._read_json_file(self.hidden_courses_path, {})
            if not isinstance(data, dict):
                return {"ids": [], "relPaths": []}
            ids = [str(x) for x in data.get("ids", []) if isinstance(x, str)]
            rels = [str(x) for x in data.get("relPaths", []) if isinstance(x, str)]
            return {"ids": ids, "relPaths": rels}

    def _save_hidden_courses(self, payload: dict[str, list[str]]) -> None:
        with self._hidden_lock:
            clean = {
                "ids": sorted(set(payload.get("ids", []))),
                "relPaths": sorted(set(payload.get("relPaths", []))),
            }
            self._atomic_write_json(self.hidden_courses_path, clean)
        self._invalidate_scan_cache()

    def unhide_courses(
        self,
        *,
        course_id: str | None = None,
        rel_path: str | None = None,
        unhide_all: bool = False,
    ) -> dict[str, Any]:
        with self._hidden_lock:
            hidden = self._load_hidden_courses()
            if unhide_all:
                removed = len(hidden["ids"]) + len(hidden["relPaths"])
                self._save_hidden_courses({"ids": [], "relPaths": []})
                return {"ok": True, "unhidden": removed, "all": True}

            before = len(hidden["ids"]) + len(hidden["relPaths"])
            if course_id:
                hidden["ids"] = [x for x in hidden["ids"] if x != course_id]
                hidden["relPaths"] = [
                    rel for rel in hidden["relPaths"]
                    if ("scratch:" + hashlib.sha1(rel.encode("utf-8")).hexdigest()[:12]) != course_id
                ]
            if rel_path:
                derived_id = "scratch:" + hashlib.sha1(rel_path.encode("utf-8")).hexdigest()[:12]
                hidden["relPaths"] = [x for x in hidden["relPaths"] if x != rel_path]
                hidden["ids"] = [x for x in hidden["ids"] if x != derived_id]
            after = len(hidden["ids"]) + len(hidden["relPaths"])
            self._save_hidden_courses(hidden)
            return {"ok": True, "unhidden": max(0, before - after)}

    def delete_course(self, course_id: str) -> dict[str, Any]:
        """
        永久移除/隐藏指定课件：
          - uploaded：临界区内从 manifest.json 移除并安全删除 .studio-data/courses/<id> 副本（绝不触碰外部原件）
          - external：从外部入口登记表注销（绝不删除磁盘原件）
          - scratch：记入 .studio-data/hidden_courses.json 使其扫描时隐藏（绝不删除磁盘原件）
        """
        cid = urllib.parse.unquote(course_id).strip()
        if not cid or "\x00" in cid:
            raise ValueError("课件 ID 不能为空。")

        # 1. 尝试从已上传 manifest 中删除
        removed_uploaded: dict[str, Any] | None = None
        with self._manifest_lock:
            manifest = self._load_manifest()
            remaining = []
            for rec in manifest:
                if rec.get("id") == cid and removed_uploaded is None:
                    removed_uploaded = rec
                else:
                    remaining.append(rec)
            if removed_uploaded is not None:
                self._save_manifest(remaining)

        if removed_uploaded is not None:
            bundle_dir = safe_resolve_under(self.courses_dir, cid)
            if bundle_dir and bundle_dir.is_dir() and bundle_dir != self.courses_dir.resolve():
                shutil.rmtree(bundle_dir, ignore_errors=True)
            return {
                "ok": True,
                "id": cid,
                "source": "uploaded",
                "action": "deleted",
                "deleted": True,
            }

        # 2. 尝试从外部入口登记表中移除（保留磁盘原文件）
        with self._ext_lock:
            reg = self._load_ext_registry()
            entries: dict[str, dict[str, Any]] = reg["entries"]
            if cid in entries:
                removed_ext = entries.pop(cid)
                alias_id = removed_ext.get("aliasId")
                if alias_id and not any(e.get("aliasId") == alias_id for e in entries.values()):
                    reg["aliases"].pop(alias_id, None)
                self._save_ext_registry(reg)
                return {
                    "ok": True,
                    "id": cid,
                    "source": "external",
                    "action": "unregistered",
                    "deleted": True,
                }

        # 3. 尝试隐藏 scratch 扫描课件（保留磁盘原文件）
        matched_scratch_rel: str | None = None
        for c in self.scan_courses(force_refresh=True):
            if c.get("source") == "scratch" and (c.get("id") == cid or c.get("relPath") == cid):
                matched_scratch_rel = str(c.get("relPath") or "")
                cid = str(c.get("id") or cid)
                break

        if matched_scratch_rel is not None or cid.startswith("scratch:"):
            with self._hidden_lock:
                hidden = self._load_hidden_courses()
                if cid not in hidden["ids"]:
                    hidden["ids"].append(cid)
                if matched_scratch_rel and matched_scratch_rel not in hidden["relPaths"]:
                    hidden["relPaths"].append(matched_scratch_rel)
                self._save_hidden_courses(hidden)
            return {
                "ok": True,
                "id": cid,
                "source": "scratch",
                "action": "hidden",
                "deleted": True,
            }

        # 4. 幂等兜底：若该上传目录仍在磁盘但已无清单记录，安全清理
        orphan_dir = safe_resolve_under(self.courses_dir, cid)
        if orphan_dir and orphan_dir.is_dir() and orphan_dir != self.courses_dir.resolve():
            shutil.rmtree(orphan_dir, ignore_errors=True)
            self._invalidate_scan_cache()
            return {"ok": True, "id": cid, "source": "uploaded", "action": "deleted", "deleted": True}

        return {"ok": True, "id": cid, "source": "unknown", "action": "noop", "deleted": False}

    def register_external_path(
        self,
        raw_path: str,
        *,
        title: str | None = None,
        subject: str = "",
    ) -> dict[str, Any]:
        """注册任意本机路径（.html/.pdf/.zip/目录）以便通过同源 /course-file/ 安全打开。"""
        p = Path(raw_path).expanduser().resolve()
        if not p.exists():
            raise FileNotFoundError(f"找不到本机路径：{p}")

        # 如果是 ZIP，直接安全解包进 .studio-data/courses/
        if p.is_file() and p.suffix.lower() == ".zip":
            return self.import_uploaded_bytes(
                filename=p.name,
                data=p.read_bytes(),
                title=title or p.stem,
                subject=subject,
            )

        if p.is_dir():
            entry = push_to_ipad.find_entry_html_in_dir(p)
            if not entry:
                raise ValueError(f"目录中未找到 .html 入口文件：{p}")
            root_dir = p
            entry_rel = entry.relative_to(root_dir).as_posix()
            resolved_title = title or self._get_cached_title(entry)
            file_type = "htmlBundle"
            entry_file = entry
        else:
            ext = p.suffix.lower()
            if ext not in {".html", ".htm", ".pdf"}:
                raise ValueError(f"不支持打开的文件类型：{p.name}（支持 .html / .htm / .pdf / .zip 或课件目录）")
            root_dir = p.parent
            entry_rel = p.name
            resolved_title = title or (self._get_cached_title(p) if ext in {".html", ".htm"} else p.stem)
            file_type = "pdf" if ext == ".pdf" else "html"
            entry_file = p

        # 若文件本身就在 scratch_root 内，直接复用 scratch 相对路径（并自动取消该条目的隐藏状态）
        try:
            rel_scratch = entry_file.resolve().relative_to(self.scratch_root.resolve()).as_posix()
            scratch_id = "scratch:" + hashlib.sha1(rel_scratch.encode("utf-8")).hexdigest()[:12]
            self.unhide_courses(course_id=scratch_id, rel_path=rel_scratch)
            encoded = urllib.parse.quote(rel_scratch, safe="/")
            st = entry_file.stat()
            return {
                "id": scratch_id,
                "title": resolved_title,
                "relPath": rel_scratch,
                "encodedPath": encoded,
                "url": f"/course-file/{encoded}",
                "rawUrl": f"/course-file/{encoded}?raw=1",
                "absPath": str(entry_file),
                "source": "scratch",
                "type": file_type,
                "subject": subject or entry_file.parent.name,
                "size": st.st_size,
                "mtime": int(st.st_mtime),
                "pinned": rel_scratch in PINNED_COURSE_RULES,
                "dirName": entry_file.parent.name,
            }
        except ValueError:
            pass

        alias_id = hashlib.sha1(str(root_dir).encode("utf-8")).hexdigest()[:12]
        course_id = f"ext:{alias_id}:{hashlib.sha1(entry_rel.encode('utf-8')).hexdigest()[:8]}"
        entry_url_rel = f"@ext/{alias_id}/{entry_rel}"
        encoded = urllib.parse.quote(entry_url_rel, safe="/@")
        st = entry_file.stat()
        course_info = {
            "id": course_id,
            "aliasId": alias_id,
            "rootDir": str(root_dir),
            "entryRel": entry_rel,
            "title": resolved_title,
            "relPath": entry_url_rel,
            "encodedPath": encoded,
            "url": f"/course-file/{encoded}",
            "rawUrl": f"/course-file/{encoded}?raw=1",
            "absPath": str(entry_file),
            "source": "external",
            "type": file_type,
            "subject": subject or root_dir.name,
            "size": st.st_size,
            "mtime": int(st.st_mtime),
            "pinned": False,
            "dirName": root_dir.name,
        }
        with self._ext_lock:
            reg = self._load_ext_registry()
            reg["aliases"][alias_id] = str(root_dir)
            # 按 (aliasId, entryRel) 唯一去重：同目录不同 HTML 分别独立登记，重复打开同一文件就地更新
            dedup_ids = [
                k for k, v in reg["entries"].items()
                if k != course_id and v.get("aliasId") == alias_id and v.get("entryRel") == entry_rel
            ]
            for dup_id in dedup_ids:
                reg["entries"].pop(dup_id, None)
            reg["entries"][course_id] = course_info
            self._save_ext_registry(reg)
        return course_info

    def import_uploaded_bytes(
        self,
        *,
        filename: str,
        data: bytes,
        title: str | None = None,
        subject: str = "",
        preferred_entry: str | None = None,
    ) -> dict[str, Any]:
        """导入上传或局域网推送的 .html / .pdf / .zip 至 .studio-data/courses/。"""
        if not data:
            raise ValueError("上传的文件内容为空。")
        if len(data) > MAX_UPLOAD_BYTES:
            raise ValueError(f"文件体积超过上限（{push_to_ipad.format_size(MAX_UPLOAD_BYTES)}）。")

        clean_filename = Path(filename.replace("\\", "/")).name or "courseware.html"
        ext = Path(clean_filename).suffix.lower()
        if ext not in {".html", ".htm", ".pdf", ".zip"}:
            raise ValueError(f"不支持的文件格式：{clean_filename}（仅支持 .html / .htm / .pdf / .zip）")

        course_id = f"c_{int(time.time())}_{uuid.uuid4().hex[:8]}"
        dest_dir = self.courses_dir / course_id
        dest_dir.mkdir(parents=True, exist_ok=True)

        if ext == ".zip":
            # 将临时 ZIP 放在解压目录之外，杜绝污染解压根目录影响唯一顶层目录判断（R5）
            fd, tmp_zip_name = tempfile.mkstemp(prefix="inkbridge_incoming_", suffix=".zip", dir=str(self.data_dir))
            os.close(fd)
            tmp_zip = Path(tmp_zip_name)
            try:
                tmp_zip.write_bytes(data)
                entry_html = safe_extract_zip(tmp_zip, dest_dir, preferred_entry=preferred_entry)
            except Exception:
                shutil.rmtree(dest_dir, ignore_errors=True)
                raise
            finally:
                tmp_zip.unlink(missing_ok=True)

            if entry_html is None:
                # 若 ZIP 内无 HTML，检查是否有 PDF
                pdfs = sorted(dest_dir.rglob("*.pdf"))
                if pdfs:
                    entry_file = pdfs[0]
                    file_type = "pdf"
                else:
                    shutil.rmtree(dest_dir, ignore_errors=True)
                    raise ValueError("ZIP 压缩包中未找到可打开的 .html 或 .pdf 文件。")
            else:
                entry_file = entry_html
                file_type = "htmlBundle"
            entry_rel = entry_file.relative_to(dest_dir).as_posix()
            resolved_title = (title or "").strip() or (
                self._get_cached_title(entry_file) if file_type == "htmlBundle" else Path(clean_filename).stem
            )
        else:
            safe_stem = re.sub(r"[^\w\u4e00-\u9fff.-]+", "_", Path(clean_filename).stem).strip("_") or "courseware"
            saved_name = f"{safe_stem}{ext}"
            entry_file = dest_dir / saved_name
            entry_file.write_bytes(data)
            entry_rel = saved_name
            file_type = "pdf" if ext == ".pdf" else "html"
            resolved_title = (title or "").strip() or (
                self._get_cached_title(entry_file) if file_type == "html" else Path(clean_filename).stem
            )

        rel_url_path = f"@studio/{course_id}/{entry_rel}"
        encoded = urllib.parse.quote(rel_url_path, safe="/@")
        st = entry_file.stat()
        course_record = {
            "id": course_id,
            "title": resolved_title,
            "entryRel": entry_rel,
            "relPath": rel_url_path,
            "encodedPath": encoded,
            "url": f"/course-file/{encoded}",
            "rawUrl": f"/course-file/{encoded}?raw=1",
            "absPath": str(entry_file),
            "bundleDir": str(dest_dir),
            "source": "uploaded",
            "type": file_type,
            "subject": (subject or "").strip() or "局域网接收",
            "size": st.st_size,
            "mtime": int(st.st_mtime),
            "pinned": False,
            "dirName": course_id,
            "createdAt": int(time.time()),
        }

        # 清单读取 -> 插入 -> 原子写回 -> 缓存失效统一置于 _manifest_lock 临界区内，重 IO 保持在锁外
        with self._manifest_lock:
            manifest = self._load_manifest()
            manifest.insert(0, course_record)
            self._save_manifest(manifest)
        return course_record

    def _course_rank(self, rel_path: str, title: str, source: str) -> tuple[int, int, str]:
        for idx, pinned_rel in enumerate(PINNED_COURSE_RULES):
            if rel_path == pinned_rel:
                return (0, idx, rel_path)
        if source in ("uploaded", "external"):
            return (1, 0, rel_path)
        haystack = f"{rel_path} {title}".lower()
        score = sum(1 for kw in COURSE_KEYWORDS if kw in haystack)
        if rel_path.endswith("/index.html"):
            score += 2
        if score > 0:
            return (2, -score, rel_path)
        return (3, 0, rel_path)

    def scan_courses(self, *, query: str = "", force_refresh: bool = False) -> list[dict[str, Any]]:
        now = time.monotonic()
        cached_courses: list[dict[str, Any]] | None = None
        if not force_refresh:
            with self._cache_lock:
                if self._scan_cache and (now - self._scan_cache[0]) < 8.0:
                    cached_courses = list(self._scan_cache[1])

        if cached_courses is not None:
            all_courses = cached_courses
        else:
            all_courses = self._build_courses_index()
            with self._cache_lock:
                self._scan_cache = (time.monotonic(), list(all_courses))

        if query:
            q = query.strip().lower()
            all_courses = [
                c for c in all_courses
                if q in str(c.get("title", "")).lower()
                or q in str(c.get("relPath", "")).lower()
                or q in str(c.get("subject", "")).lower()
            ]
        return all_courses

    def _build_courses_index(self) -> list[dict[str, Any]]:
        results: list[dict[str, Any]] = []
        seen_abs: set[str] = set()
        hidden = self._load_hidden_courses()
        hidden_ids = set(hidden["ids"])
        hidden_rels = set(hidden["relPaths"])

        # 1. 已上传 / 推送的 Studio 课件
        for rec in self._load_manifest():
            abs_p = Path(rec.get("absPath", ""))
            if abs_p.is_file():
                seen_abs.add(str(abs_p.resolve()))
                results.append(rec)

        # 2. 用户显式打开的本机外部课件（支持同目录多份入口独立登记）
        ext_reg = self._load_ext_registry()
        for rec in ext_reg.get("entries", {}).values():
            abs_p = Path(rec.get("absPath", ""))
            if abs_p.is_file() and str(abs_p.resolve()) not in seen_abs:
                seen_abs.add(str(abs_p.resolve()))
                results.append(rec)

        # 3. 自动扫描 scratch_root（最大深度 3，优先置顶教学课件，跳过已永久隐藏条目）
        if self.scratch_root.is_dir():
            base_depth = len(self.scratch_root.parts)
            for root, dirs, files in os.walk(self.scratch_root):
                root_path = Path(root)
                depth = len(root_path.parts) - base_depth
                if depth >= 3:
                    dirs[:] = []
                else:
                    dirs[:] = sorted(
                        d for d in dirs
                        if d not in SCAN_SKIP_DIRS and not d.startswith(".")
                    )
                for fname in sorted(files):
                    if fname.startswith(".") or not fname.lower().endswith((".html", ".htm")):
                        continue
                    full_path = root_path / fname
                    resolved_str = str(full_path.resolve())
                    if resolved_str in seen_abs:
                        continue
                    try:
                        st = full_path.stat()
                    except OSError:
                        continue
                    if st.st_size < 128:
                        continue
                    rel_posix = full_path.relative_to(self.scratch_root).as_posix()
                    scratch_id = "scratch:" + hashlib.sha1(rel_posix.encode("utf-8")).hexdigest()[:12]
                    if scratch_id in hidden_ids or rel_posix in hidden_rels:
                        continue
                    title = self._get_cached_title(full_path)
                    encoded = urllib.parse.quote(rel_posix, safe="/")
                    is_pinned = rel_posix in PINNED_COURSE_RULES
                    seen_abs.add(resolved_str)
                    results.append({
                        "id": scratch_id,
                        "title": title,
                        "relPath": rel_posix,
                        "encodedPath": encoded,
                        "url": f"/course-file/{encoded}",
                        "rawUrl": f"/course-file/{encoded}?raw=1",
                        "absPath": resolved_str,
                        "source": "scratch",
                        "type": "html",
                        "subject": root_path.name if depth > 0 else "本地课件",
                        "size": st.st_size,
                        "mtime": int(st.st_mtime),
                        "pinned": is_pinned,
                        "dirName": root_path.name if depth > 0 else "",
                    })

        results.sort(key=lambda c: self._course_rank(str(c.get("relPath", "")), str(c.get("title", "")), str(c.get("source", ""))))
        return results

    def resolve_course_file(self, encoded_relpath: str) -> Path | None:
        """将 /course-file/<encoded_relpath> 解析为本机受控路径。"""
        decoded = urllib.parse.unquote(encoded_relpath).lstrip("/")
        if not decoded or "\x00" in decoded:
            return None

        if decoded.startswith("@studio/"):
            rest = decoded[len("@studio/"):]
            parts = rest.split("/", 1)
            if len(parts) != 2 or not parts[0] or not parts[1]:
                return None
            course_dir = safe_resolve_under(self.courses_dir, parts[0])
            if not course_dir or not course_dir.is_dir():
                return None
            return safe_resolve_under(course_dir, parts[1])

        if decoded.startswith("@ext/"):
            rest = decoded[len("@ext/"):]
            parts = rest.split("/", 1)
            if len(parts) != 2 or not parts[0] or not parts[1]:
                return None
            reg = self._load_ext_registry()
            root_dir_str = reg.get("aliases", {}).get(parts[0])
            if not root_dir_str:
                return None
            root_dir = Path(root_dir_str)
            if not root_dir.is_dir():
                return None
            return safe_resolve_under(root_dir, parts[1])

        return safe_resolve_under(self.scratch_root, decoded)

    def registered_bundle_root(self, source: Path, course_id: str = "") -> Path | None:
        """仅接受登记过且与当前入口完全匹配的包根，不从请求中的 ../ 或 entry 猜测上级目录。"""
        entry = source.resolve()
        if not entry.is_file() or entry.suffix.lower() not in {".html", ".htm"}:
            return None
        records = self._load_manifest() + list(self._load_ext_registry()["entries"].values())
        for record in records:
            if not isinstance(record, dict) or record.get("type") != "htmlBundle":
                continue
            if course_id and record.get("id") != course_id:
                continue
            root_name = record.get("bundleDir") or record.get("rootDir")
            entry_rel = record.get("entryRel")
            if not root_name or not entry_rel or not record.get("absPath"):
                continue
            root = Path(root_name).resolve()
            if Path(record["absPath"]).resolve() == entry and safe_resolve_under(root, entry_rel) == entry:
                return root
        return None

    def resolve_local_source_for_push(self, payload: dict[str, Any]) -> tuple[Path, str | None]:
        """根据前端传入的 coursePath / relPath / url / courseId 解析待推送到 iPad 的真实本地路径。"""
        raw_path = (
            payload.get("coursePath")
            or payload.get("relPath")
            or payload.get("url")
            or payload.get("path")
            or ""
        )
        course_id = str(payload.get("courseId") or "").strip()

        if course_id and not raw_path:
            for c in self.scan_courses():
                if c.get("id") == course_id:
                    raw_path = c.get("absPath") or c.get("relPath") or ""
                    break

        raw_str = str(raw_path).strip()
        if not raw_str:
            raise ValueError("缺少要推送的课件路径参数（coursePath / relPath / courseId）。")

        if raw_str.startswith("/course-file/"):
            rel_part = raw_str[len("/course-file/"):].split("?", 1)[0]
            resolved = self.resolve_course_file(rel_part)
            if resolved and resolved.exists():
                return resolved, None
            raise FileNotFoundError(f"找不到课件文件：{raw_str}")

        if raw_str.startswith(("@studio/", "@ext/")):
            resolved = self.resolve_course_file(raw_str)
            if resolved and resolved.exists():
                return resolved, None
            raise FileNotFoundError(f"找不到课件文件：{raw_str}")

        p = Path(raw_str).expanduser()
        if p.is_absolute():
            if p.exists():
                return p.resolve(), None
            raise FileNotFoundError(f"找不到本机文件或目录：{p}")

        candidate = safe_resolve_under(self.scratch_root, raw_str)
        if candidate and candidate.exists():
            return candidate, None

        raise FileNotFoundError(f"无法定位待推送课件：{raw_str}")


def build_fallback_landing_html(ctx: StudioContext) -> str:
    courses = ctx.scan_courses()[:12]
    design_ready = (ctx.project_root / "design" / "ui-reference.html").is_file()
    items_html = []
    for c in courses:
        t = html_lib.escape(str(c["title"]))
        u = html_lib.escape(str(c["url"]))
        r = html_lib.escape(str(c["relPath"]))
        pin = '<span class="badge">推荐</span>' if c.get("pinned") else ""
        items_html.append(
            f'<li><a href="{u}" target="_blank" rel="noopener">{t}</a>{pin}<code>{r}</code></li>'
        )
    list_markup = "\n".join(items_html) or "<li>暂无本地课件，请使用 POST /api/courses/upload 导入。</li>"
    design_link = (
        '<a class="btn" href="/design/ui-reference.html">查看设计规范页</a>'
        if design_ready
        else '<span class="muted">design/ui-reference.html 待就绪</span>'
    )
    return f"""<!DOCTYPE html>
<html lang="zh-CN">
<head>
  <meta charset="utf-8" />
  <meta name="viewport" content="width=device-width, initial-scale=1" />
  <title>墨页 Studio 本地服务</title>
  <style>
    :root {{ color-scheme: light; }}
    body {{ margin: 0; font-family: -apple-system, BlinkMacSystemFont, "PingFang SC", sans-serif; background: #f6f7f9; color: #1b2230; }}
    .wrap {{ max-width: 860px; margin: 40px auto; padding: 28px 32px; background: #fff; border: 1px solid #e3e7ef; border-radius: 14px; }}
    h1 {{ margin: 0 0 8px; font-size: 22px; }}
    p {{ color: #566074; font-size: 14px; line-height: 1.6; }}
    .bar {{ display: flex; gap: 12px; align-items: center; margin: 18px 0 24px; flex-wrap: wrap; }}
    .btn {{ display: inline-block; padding: 8px 14px; border-radius: 8px; background: #1e78ff; color: #fff; text-decoration: none; font-size: 13px; }}
    .btn.sec {{ background: #eef2f8; color: #1b2230; }}
    .muted {{ font-size: 13px; color: #7a8599; }}
    ul {{ list-style: none; padding: 0; margin: 0; }}
    li {{ display: flex; flex-wrap: wrap; gap: 8px; align-items: center; padding: 10px 0; border-bottom: 1px solid #eff2f7; }}
    li a {{ color: #1e78ff; text-decoration: none; font-weight: 500; }}
    li code {{ font-size: 12px; color: #6c778c; margin-left: auto; }}
    .badge {{ font-size: 11px; padding: 2px 6px; border-radius: 4px; background: #e8f1ff; color: #1e78ff; }}
  </style>
</head>
<body>
  <div class="wrap">
    <h1>墨页（InkBridge）Studio 本地服务已运行</h1>
    <p>当前未检测到 <code>web-preview/index.html</code>，已显示服务端诊断入口。静态托管、同源课件代理、AI Proxy、iPad 推送与本地存储 API 均已就绪。</p>
    <div class="bar">
      {design_link}
      <a class="btn sec" href="/api/courses">查看课件列表 JSON</a>
      <a class="btn sec" href="/api/info">查看服务状态 JSON</a>
      <a class="btn sec" href="/bridge/InkHTMLBridge.js">查看注入桥脚本</a>
    </div>
    <h2 style="font-size:15px;margin:0 0 10px;">已扫描的本地教学课件（同源代理入口）</h2>
    <ul>{list_markup}</ul>
  </div>
</body>
</html>
"""


class StudioRequestHandler(BaseHTTPRequestHandler):
    server_version = "InkBridgeStudio/1.0"
    protocol_version = "HTTP/1.1"

    @property
    def ctx(self) -> StudioContext:
        return self.server.ctx  # type: ignore[attr-defined]

    def log_message(self, format: str, *args: Any) -> None:
        if getattr(self.server, "quiet", False):
            return
        ts = time.strftime("%H:%M:%S")
        sys.stderr.write(f"[{ts}] {self.address_string()} - {format % args}\n")

    def _send_cors_headers(self) -> None:
        self.send_header("Access-Control-Allow-Origin", "*")
        self.send_header("Access-Control-Allow-Methods", "GET, POST, PUT, DELETE, OPTIONS")
        self.send_header(
            "Access-Control-Allow-Headers",
            "Content-Type, Authorization, X-InkBridge-Filename, X-InkBridge-Title, X-InkBridge-Subject, X-InkBridge-Entry, X-InkBridge-Base-Rev",
        )

    def _send_bytes(
        self,
        data: bytes,
        *,
        status: int = 200,
        content_type: str = "application/octet-stream",
        extra_headers: dict[str, str] | None = None,
        head_only: bool = False,
    ) -> None:
        self.send_response(status)
        self.send_header("Content-Type", content_type)
        self.send_header("Content-Length", str(len(data)))
        self._send_cors_headers()
        if extra_headers:
            for k, v in extra_headers.items():
                self.send_header(k, v)
        self.end_headers()
        if not head_only and data:
            self.wfile.write(data)

    def _send_json(self, payload: Any, status: int = 200, extra_headers: dict[str, str] | None = None) -> None:
        raw = json.dumps(payload, ensure_ascii=False).encode("utf-8")
        self._send_bytes(
            raw,
            status=status,
            content_type="application/json; charset=utf-8",
            extra_headers={"Cache-Control": "no-store", **(extra_headers or {})},
        )

    def _read_request_body(self, max_bytes: int = MAX_UPLOAD_BYTES) -> bytes:
        length_str = self.headers.get("Content-Length", "0").strip()
        if not length_str.isascii() or not length_str.isdigit():
            raise ValueError("请求体长度无效，未保存。")
        length = int(length_str)
        if length > max_bytes:
            raise ValueError(f"请求体超过允许上限（{push_to_ipad.format_size(max_bytes)}）。")
        if length == 0:
            return b""
        data = self.rfile.read(length)
        if len(data) != length:
            raise ValueError(f"收到的请求体不完整（{len(data)}/{length} 字节），未保存。")
        return data

    def _write_storage(self, key: str) -> None:
        raw = self._read_request_body(max_bytes=64 * 1024 * 1024)
        content_type = self.headers.get("Content-Type", "").split(";", 1)[0].strip().lower()
        result = self.ctx.put_storage(
            key, raw, base_rev=self._parse_base_rev_header(), require_json=content_type == "application/json"
        )
        self._send_json(result, status=200)

    def _read_json_body(self) -> dict[str, Any]:
        raw = self._read_request_body(max_bytes=64 * 1024 * 1024)
        if not raw.strip():
            return {}
        data = json.loads(raw.decode("utf-8"))
        if not isinstance(data, dict):
            raise ValueError("请求体必须为 JSON 对象。")
        return data

    def _serve_file_with_range(self, file_path: Path, *, head_only: bool = False, cache_control: str = "no-cache") -> None:
        if not file_path.is_file():
            self._send_json({"ok": False, "error": "文件不存在"}, status=404)
            return
        st = file_path.stat()
        file_size = st.st_size
        mime = guess_mime_type(file_path)
        range_header = self.headers.get("Range")

        if range_header and range_header.startswith("bytes="):
            spec = range_header[6:].split(",")[0].strip()
            start_s, _, end_s = spec.partition("-")
            try:
                if start_s == "":
                    suffix_len = int(end_s)
                    start = max(0, file_size - suffix_len)
                    end = file_size - 1
                else:
                    start = int(start_s)
                    end = int(end_s) if end_s else file_size - 1
            except ValueError:
                self._send_bytes(b"Invalid Range", status=416, content_type="text/plain")
                return

            if start < 0 or start >= file_size or end < start:
                self._send_bytes(
                    b"Range Not Satisfiable",
                    status=416,
                    content_type="text/plain",
                    extra_headers={"Content-Range": f"bytes */{file_size}"},
                )
                return

            end = min(end, file_size - 1)
            chunk_len = end - start + 1
            self.send_response(206)
            self.send_header("Content-Type", mime)
            self.send_header("Accept-Ranges", "bytes")
            self.send_header("Content-Range", f"bytes {start}-{end}/{file_size}")
            self.send_header("Content-Length", str(chunk_len))
            self.send_header("Cache-Control", cache_control)
            self._send_cors_headers()
            self.end_headers()
            if not head_only:
                with open(file_path, "rb") as f:
                    f.seek(start)
                    remaining = chunk_len
                    while remaining > 0:
                        buf = f.read(min(65536, remaining))
                        if not buf:
                            break
                        self.wfile.write(buf)
                        remaining -= len(buf)
            return

        self.send_response(200)
        self.send_header("Content-Type", mime)
        self.send_header("Accept-Ranges", "bytes")
        self.send_header("Content-Length", str(file_size))
        self.send_header("Cache-Control", cache_control)
        self._send_cors_headers()
        self.end_headers()
        if not head_only:
            with open(file_path, "rb") as f:
                shutil.copyfileobj(f, self.wfile, length=65536)

    # ---------- HTTP Verbs ----------

    def do_OPTIONS(self) -> None:
        self.send_response(204)
        self._send_cors_headers()
        self.send_header("Content-Length", "0")
        self.end_headers()

    def do_HEAD(self) -> None:
        self._handle_get(head_only=True)

    def do_GET(self) -> None:
        self._handle_get(head_only=False)

    def _parse_base_rev_header(self) -> int | None:
        raw_rev = self.headers.get("X-InkBridge-Base-Rev", "").strip()
        if not raw_rev:
            return None
        try:
            return int(raw_rev)
        except ValueError as exc:
            raise ValueError(f"X-InkBridge-Base-Rev 必须为整数，当前值：{raw_rev}") from exc

    def _send_storage_conflict(self, exc: StorageConflictError) -> None:
        self._send_json(
            {
                "ok": False,
                "conflict": True,
                "error": str(exc),
                "key": exc.key,
                "baseRev": exc.base_rev,
                "currentRev": exc.current_rev,
                "current": exc.current_data,
            },
            status=409,
        )

    def do_POST(self) -> None:
        parsed = urllib.parse.urlsplit(self.path)
        path = parsed.path

        try:
            if path == "/api/ai-proxy":
                self._handle_ai_proxy()
            elif path == "/api/ai/models":
                self._handle_ai_models()
            elif path == "/api/push-to-ipad":
                self._handle_push_to_ipad()
            elif path in ("/api/courses/upload", "/api/push"):
                self._handle_course_upload()
            elif path == "/api/courses/open-path":
                self._handle_open_local_path()
            elif path == "/api/courses/unhide":
                payload = self._read_json_body()
                res = self.ctx.unhide_courses(
                    course_id=payload.get("id"),
                    rel_path=payload.get("relPath"),
                    unhide_all=bool(payload.get("all", False)),
                )
                self._send_json(res, status=200)
            elif path.startswith("/api/storage/"):
                self._write_storage(path[len("/api/storage/"):])
            else:
                self._send_json({"ok": False, "error": f"未知接口：{path}"}, status=404)
        except StorageConflictError as exc:
            self._send_storage_conflict(exc)
        except InvalidCoursewareEntryError as exc:
            self._send_json({"ok": False, "error": str(exc)}, status=422)
        except ValueError as exc:
            self._send_json({"ok": False, "error": str(exc)}, status=400)
        except FileNotFoundError as exc:
            self._send_json({"ok": False, "error": str(exc)}, status=404)
        except Exception as exc:
            self._send_json({"ok": False, "error": f"服务端内部异常：{exc}"}, status=500)

    def do_PUT(self) -> None:
        parsed = urllib.parse.urlsplit(self.path)
        path = parsed.path
        try:
            if path.startswith("/api/storage/"):
                self._write_storage(path[len("/api/storage/"):])
            else:
                self._send_json({"ok": False, "error": f"不支持 PUT：{path}"}, status=405)
        except StorageConflictError as exc:
            self._send_storage_conflict(exc)
        except InvalidCoursewareEntryError as exc:
            self._send_json({"ok": False, "error": str(exc)}, status=422)
        except ValueError as exc:
            self._send_json({"ok": False, "error": str(exc)}, status=400)
        except Exception as exc:
            self._send_json({"ok": False, "error": f"服务端内部异常：{exc}"}, status=500)

    def do_DELETE(self) -> None:
        parsed = urllib.parse.urlsplit(self.path)
        path = parsed.path
        try:
            if path.startswith("/api/storage/"):
                key = path[len("/api/storage/"):]
                res = self.ctx.delete_storage(key)
                self._send_json(res, status=200)
            elif path.startswith("/api/courses/"):
                course_id = path[len("/api/courses/"):]
                res = self.ctx.delete_course(course_id)
                self._send_json(res, status=200)
            else:
                self._send_json({"ok": False, "error": f"不支持 DELETE：{path}"}, status=405)
        except ValueError as exc:
            self._send_json({"ok": False, "error": str(exc)}, status=400)
        except Exception as exc:
            self._send_json({"ok": False, "error": f"服务端内部异常：{exc}"}, status=500)

    # ---------- GET Handlers ----------

    def _handle_get(self, *, head_only: bool) -> None:
        parsed = urllib.parse.urlsplit(self.path)
        path = parsed.path
        qs = urllib.parse.parse_qs(parsed.query)

        # 1. 服务健康/元信息（兼容 push_to_ipad.py --check 与 FlyingFox LANServerInfoResponse）
        if path in ("/api/info", "/api/health"):
            courses = self.ctx.scan_courses()
            subjects = sorted({str(c.get("subject")) for c in courses if c.get("subject")})
            payload = {
                "ok": True,
                "appName": "墨页 Studio",
                "name": "墨页 Studio (Mac 浏览器版)",
                "deviceName": "Mac Browser Studio",
                "version": "1.0.0",
                "serviceVersion": "1.0.0",
                "mode": "browser-studio",
                "host": self.ctx.host,
                "port": self.ctx.port,
                "subjects": subjects,
                "acceptedExtensions": ["html", "htm", "zip", "pdf"],
                "maxUploadBytes": MAX_UPLOAD_BYTES,
                "coursesCount": len(courses),
                "webPreviewReady": (self.ctx.project_root / "web-preview" / "index.html").is_file(),
                "designReady": (self.ctx.project_root / "design" / "notability-design-system.css").is_file(),
                "vendorReady": {
                    "katex": (self.ctx.project_root / "vendor" / "katex" / "katex.min.js").is_file(),
                    "functionPlot": (self.ctx.project_root / "vendor" / "function-plot" / "function-plot.js").is_file(),
                },
            }
            self._send_json(payload, status=200)
            return

        # 2. 本地课件扫描列表
        if path == "/api/courses":
            q = qs.get("q", [""])[0]
            refresh = qs.get("refresh", ["0"])[0] in ("1", "true", "yes")
            courses = self.ctx.scan_courses(query=q, force_refresh=refresh)
            limit_s = qs.get("limit", [""])[0]
            if limit_s.isdigit():
                courses = courses[: int(limit_s)]
            self._send_json({
                "ok": True,
                "scratchRoot": str(self.ctx.scratch_root),
                "count": len(courses),
                "courses": courses,
            })
            return

        # 3. 本地持久化存储读取
        if path == "/api/storage" or path == "/api/storage/":
            keys = self.ctx.list_storage_keys()
            self._send_json({"ok": True, "keys": keys})
            return

        if path.startswith("/api/storage/"):
            key = path[len("/api/storage/"):]
            try:
                exists, raw, mime = self.ctx.get_storage(key)
            except ValueError as exc:
                self._send_json({"ok": False, "error": str(exc)}, status=400)
                return
            if not exists or raw is None:
                self._send_json({"ok": False, "exists": False, "key": key, "data": None}, status=404)
                return
            if qs.get("envelope", ["0"])[0] in ("1", "true"):
                try:
                    data_obj = json.loads(raw.decode("utf-8"))
                except json.JSONDecodeError:
                    data_obj = raw.decode("utf-8", errors="replace")
                self._send_json({"ok": True, "exists": True, "key": key, "data": data_obj})
            else:
                self._send_bytes(
                    raw,
                    status=200,
                    content_type=mime,
                    extra_headers={"Cache-Control": "no-store"},
                    head_only=head_only,
                )
            return

        # 4. 桥接脚本直出
        if path == "/bridge/InkHTMLBridge.js":
            js_src, label = resolve_bridge_script(self.ctx.project_root)
            self._send_bytes(
                js_src.encode("utf-8"),
                status=200,
                content_type="application/javascript; charset=utf-8",
                extra_headers={
                    "Cache-Control": "no-cache",
                    "X-InkBridge-Script-Source": label,
                },
                head_only=head_only,
            )
            return

        # 5. 同源本地课件与同目录静态资源代理
        if path.startswith("/course-file/"):
            encoded_rel = path[len("/course-file/"):]
            if ".." in urllib.parse.unquote(encoded_rel).split("/"):
                self._send_json({"ok": False, "error": "禁止路径穿越访问。"}, status=403)
                return
            target = self.ctx.resolve_course_file(encoded_rel)
            if target is None:
                self._send_json({"ok": False, "error": "非法或未授权的课件路径。"}, status=403)
                return
            if target.is_dir():
                idx_file = push_to_ipad.find_entry_html_in_dir(target)
                if idx_file:
                    target = idx_file
            if not target.is_file():
                self._send_json({"ok": False, "error": "找不到请求的课件或静态资源。"}, status=404)
                return

            raw_mode = qs.get("raw", ["0"])[0] in ("1", "true", "yes")
            if target.suffix.lower() in (".html", ".htm") and not raw_mode:
                data = inject_bridge_into_html(target.read_bytes(), "/bridge/InkHTMLBridge.js")
                self._send_bytes(
                    data,
                    status=200,
                    content_type="text/html; charset=utf-8",
                    extra_headers={"Cache-Control": "no-cache"},
                    head_only=head_only,
                )
                return

            self._serve_file_with_range(target, head_only=head_only, cache_control="no-cache")
            return

        # 6. 静态目录托管：/design/*、/vendor/*、/web-preview/*、/
        static_mounts = (
            ("/design/", self.ctx.project_root / "design"),
            ("/vendor/", self.ctx.project_root / "vendor"),
            ("/web-preview/", self.ctx.project_root / "web-preview"),
        )
        for prefix, mount_dir in static_mounts:
            if path.startswith(prefix):
                rel = urllib.parse.unquote(path[len(prefix):])
                if not rel or rel.endswith("/"):
                    rel = rel + "index.html"
                target = safe_resolve_under(mount_dir, rel)
                if target is None:
                    self._send_json({"ok": False, "error": "禁止访问目录外文件。"}, status=403)
                    return
                if not target.is_file():
                    self._send_json({"ok": False, "error": f"静态资源不存在：{path}"}, status=404)
                    return
                cache = "public, max-age=3600" if prefix == "/vendor/" else "no-cache"
                self._serve_file_with_range(target, head_only=head_only, cache_control=cache)
                return

        # 7. 根路径及 web-preview 根相对静态文件
        web_preview_dir = self.ctx.project_root / "web-preview"
        if path in ("/", "/index.html"):
            wp_index = web_preview_dir / "index.html"
            if wp_index.is_file():
                self._serve_file_with_range(wp_index, head_only=head_only, cache_control="no-cache")
            else:
                landing = build_fallback_landing_html(self.ctx).encode("utf-8")
                self._send_bytes(landing, status=200, content_type="text/html; charset=utf-8", head_only=head_only)
            return

        rel_root = urllib.parse.unquote(path.lstrip("/"))
        wp_asset = safe_resolve_under(web_preview_dir, rel_root)
        if wp_asset and wp_asset.is_file():
            self._serve_file_with_range(wp_asset, head_only=head_only, cache_control="no-cache")
            return

        self._send_json({"ok": False, "error": f"资源未找到：{path}"}, status=404)

    # ---------- POST Handlers ----------

    def _handle_open_local_path(self) -> None:
        payload = self._read_json_body()
        raw_path = str(payload.get("path") or "").strip()
        if not raw_path:
            raise ValueError("请提供要打开的本机文件或目录路径（path）。")
        course = self.ctx.register_external_path(
            raw_path,
            title=payload.get("title"),
            subject=str(payload.get("subject") or ""),
        )
        self._send_json({"ok": True, "course": course, "url": course["url"]}, status=200)

    def _handle_course_upload(self) -> None:
        content_type = self.headers.get("Content-Type", "")
        raw_body = self._read_request_body(max_bytes=MAX_UPLOAD_BYTES)

        hdr_filename = urllib.parse.unquote(self.headers.get("X-InkBridge-Filename", "").strip())
        hdr_title = urllib.parse.unquote(self.headers.get("X-InkBridge-Title", "").strip())
        hdr_subject = urllib.parse.unquote(self.headers.get("X-InkBridge-Subject", "").strip())
        hdr_entry = urllib.parse.unquote(self.headers.get("X-InkBridge-Entry", "").strip())

        if content_type.lower().startswith("multipart/form-data"):
            fields, files = parse_multipart_form(raw_body, content_type)
            file_item = files.get("file") or (next(iter(files.values())) if files else None)
            if not file_item:
                raise ValueError("multipart 上传中缺少文件字段（file）。")
            filename = fields.get("filename") or hdr_filename or file_item["filename"]
            title = fields.get("title") or hdr_title or None
            subject = fields.get("subject") or hdr_subject or ""
            preferred_entry = fields.get("entry") or fields.get("entryRelativePath") or hdr_entry or None
            data = file_item["data"]
        else:
            if not raw_body:
                raise ValueError("上传内容为空。")
            filename = hdr_filename or "uploaded_courseware.html"
            title = hdr_title or None
            subject = hdr_subject or ""
            preferred_entry = hdr_entry or None
            data = raw_body

        course = self.ctx.import_uploaded_bytes(
            filename=filename,
            data=data,
            title=title,
            subject=subject,
            preferred_entry=preferred_entry,
        )
        self._send_json(
            {
                "ok": True,
                "id": course["id"],
                "title": course["title"],
                "subject": course["subject"],
                "url": course["url"],
                "course": course,
                "message": f"已成功导入课件「{course['title']}」",
            },
            status=200,
        )

    def _handle_ai_proxy(self) -> None:
        payload = self._read_json_body()
        target_url = str(payload.get("targetUrl") or "").strip()
        if not target_url:
            raise ValueError("缺少目标 AI 接口地址（targetUrl）。")

        parsed = urllib.parse.urlparse(target_url)
        if parsed.scheme not in ("http", "https") or not parsed.netloc:
            raise ValueError(f"仅允许代理 http:// 或 https:// 协议请求，当前：{target_url}")

        method = str(payload.get("method") or "POST").upper()
        if method not in ("GET", "POST", "PUT", "PATCH", "DELETE"):
            raise ValueError(f"不支持的代理 HTTP 方法：{method}")

        raw_headers = payload.get("headers") or {}
        if not isinstance(raw_headers, dict):
            raise ValueError("headers 必须为键值对对象。")

        hop_by_hop = {"host", "content-length", "connection", "accept-encoding", "transfer-encoding"}
        fwd_headers: dict[str, str] = {}
        for k, v in raw_headers.items():
            if not isinstance(k, str) or k.lower() in hop_by_hop:
                continue
            fwd_headers[k] = str(v)

        body_obj = payload.get("body")
        body_bytes: bytes | None = None
        if body_obj is not None and method != "GET":
            if isinstance(body_obj, (dict, list)):
                body_bytes = json.dumps(body_obj, ensure_ascii=False).encode("utf-8")
                if not any(k.lower() == "content-type" for k in fwd_headers):
                    fwd_headers["Content-Type"] = "application/json"
            elif isinstance(body_obj, str):
                body_bytes = body_obj.encode("utf-8")
            else:
                body_bytes = str(body_obj).encode("utf-8")

        timeout = float(payload.get("timeout") or 60.0)
        timeout = max(3.0, min(timeout, 180.0))

        req = urllib.request.Request(target_url, data=body_bytes, headers=fwd_headers, method=method)
        # 对回环地址绕过系统代理，公网 AI 接口尊重系统环境代理
        is_loopback = (parsed.hostname or "").lower() in ("127.0.0.1", "localhost", "::1")
        opener = (
            urllib.request.build_opener(urllib.request.ProxyHandler({}))
            if is_loopback
            else urllib.request.build_opener()
        )

        t0 = time.monotonic()
        try:
            with opener.open(req, timeout=timeout) as resp:
                elapsed_ms = round((time.monotonic() - t0) * 1000.0, 1)
                resp_bytes = resp.read()
                resp_ct = resp.headers.get("Content-Type", "application/json; charset=utf-8")
                self._send_bytes(
                    resp_bytes,
                    status=resp.status,
                    content_type=resp_ct,
                    extra_headers={
                        "X-InkBridge-Proxy-Latency-Ms": str(elapsed_ms),
                        "X-InkBridge-Upstream-Status": str(resp.status),
                    },
                )
        except urllib.error.HTTPError as exc:
            elapsed_ms = round((time.monotonic() - t0) * 1000.0, 1)
            err_bytes = exc.read()
            err_ct = exc.headers.get("Content-Type", "application/json; charset=utf-8") if exc.headers else "application/json; charset=utf-8"
            self._send_bytes(
                err_bytes or json.dumps({"ok": False, "error": str(exc)}, ensure_ascii=False).encode("utf-8"),
                status=exc.code,
                content_type=err_ct,
                extra_headers={
                    "X-InkBridge-Proxy-Latency-Ms": str(elapsed_ms),
                    "X-InkBridge-Upstream-Status": str(exc.code),
                },
            )
        except Exception as exc:
            elapsed_ms = round((time.monotonic() - t0) * 1000.0, 1)
            self._send_json(
                {
                    "ok": False,
                    "error": f"无法连接上游 AI 接口（{target_url}）：{exc}",
                    "targetUrl": target_url,
                    "latencyMs": elapsed_ms,
                },
                status=502,
            )

    def _handle_ai_models(self) -> None:
        """
        本地 AI 模型探测代理接口（POST /api/ai/models）：
        仅允许本机回环调用；服务端转发至 OpenAI 兼容 / Gemini 原生 / Anthropic 兼容 /models 接口，
        绕过浏览器 CORS 限制，绝不将 API Key 写入磁盘或输出日志。
        """
        client_ip = (self.client_address[0] or "").strip() if self.client_address else ""
        if client_ip not in ("127.0.0.1", "::1", "::ffff:127.0.0.1"):
            self._send_json({"ok": False, "error": "仅允许本机回环访问 /api/ai/models 接口。", "models": []}, status=403)
            return

        payload = self._read_json_body()
        raw_provider = str(payload.get("provider") or "openai").strip().lower()
        raw_base = str(payload.get("baseUrl") or payload.get("baseURL") or "").strip()
        api_key = str(payload.get("apiKey") or "").strip()

        if not raw_base:
            raise ValueError("缺少 AI 服务基础地址（baseUrl）。")

        parsed_base = urllib.parse.urlparse(raw_base)
        if parsed_base.scheme not in ("http", "https") or not parsed_base.netloc:
            raise ValueError("仅支持 http:// 或 https:// 协议的 AI 服务地址。")

        if raw_provider in ("gemini", "gemininative", "gemini-native", "gemini_native"):
            provider = "gemini"
        elif raw_provider in ("anthropic", "anthropiccompatible", "anthropic-compatible", "anthropic_compatible"):
            provider = "anthropic"
        else:
            provider = "openai"

        base_clean = raw_base.rstrip("/")
        headers: dict[str, str] = {"Accept": "application/json", "User-Agent": "InkBridgeStudio/1.0"}

        if provider == "gemini":
            # 去掉用户可能粘贴的具体动作后缀，确保指向 /models
            base_clean = re.sub(r"/models(?:/[^/]+)?(?::[A-Za-z]+)?$", "", base_clean, flags=re.IGNORECASE)
            parsed_g = urllib.parse.urlparse(base_clean)
            if not parsed_g.path or parsed_g.path == "/":
                base_clean = base_clean + "/v1beta"
            query_parts = ["pageSize=100"]
            if api_key:
                query_parts.insert(0, "key=" + urllib.parse.quote(api_key, safe=""))
            target_url = f"{base_clean}/models?{'&'.join(query_parts)}"
            safe_url_for_err = f"{base_clean}/models"
        elif provider == "anthropic":
            base_clean = re.sub(r"/(?:messages|models)$", "", base_clean, flags=re.IGNORECASE)
            parsed_a = urllib.parse.urlparse(base_clean)
            if not parsed_a.path or parsed_a.path == "/":
                base_clean = base_clean + "/v1"
            target_url = f"{base_clean}/models"
            safe_url_for_err = target_url
            headers["anthropic-version"] = "2023-06-01"
            if api_key:
                headers["x-api-key"] = api_key
        else:
            base_clean = re.sub(
                r"/(?:chat/completions|responses|completions|models)$",
                "",
                base_clean,
                flags=re.IGNORECASE,
            )
            target_url = f"{base_clean}/models"
            safe_url_for_err = target_url
            if api_key:
                headers["Authorization"] = f"Bearer {api_key}"

        timeout = float(payload.get("timeout") or 20.0)
        timeout = max(3.0, min(timeout, 60.0))

        req = urllib.request.Request(target_url, headers=headers, method="GET")
        is_loopback = (parsed_base.hostname or "").lower() in ("127.0.0.1", "localhost", "::1")
        opener = (
            urllib.request.build_opener(urllib.request.ProxyHandler({}))
            if is_loopback
            else urllib.request.build_opener()
        )

        t0 = time.monotonic()
        try:
            with opener.open(req, timeout=timeout) as resp:
                elapsed_ms = round((time.monotonic() - t0) * 1000.0, 1)
                raw_resp = resp.read()
        except urllib.error.HTTPError as exc:
            elapsed_ms = round((time.monotonic() - t0) * 1000.0, 1)
            err_body = exc.read().decode("utf-8", errors="replace")[:400]
            if api_key:
                err_body = err_body.replace(api_key, "***")
            self._send_json(
                {
                    "ok": False,
                    "error": f"上游模型列表接口返回 HTTP {exc.code}",
                    "upstreamStatus": exc.code,
                    "detail": err_body,
                    "latencyMs": elapsed_ms,
                    "models": [],
                },
                status=exc.code if 400 <= exc.code < 600 else 502,
            )
            return
        except Exception as exc:
            elapsed_ms = round((time.monotonic() - t0) * 1000.0, 1)
            err_msg = str(exc)
            if api_key:
                err_msg = err_msg.replace(api_key, "***")
            self._send_json(
                {
                    "ok": False,
                    "error": f"无法连接模型列表接口（{safe_url_for_err}）：{err_msg}",
                    "latencyMs": elapsed_ms,
                    "models": [],
                },
                status=502,
            )
            return

        try:
            data = json.loads(raw_resp.decode("utf-8", errors="replace"))
        except json.JSONDecodeError as exc:
            self._send_json(
                {
                    "ok": False,
                    "error": f"上游返回的模型列表不是有效 JSON：{exc}",
                    "latencyMs": elapsed_ms,
                    "models": [],
                },
                status=502,
            )
            return

        models = _parse_discovered_ai_models(data, provider)
        self._send_json(
            {
                "ok": True,
                "provider": provider,
                "count": len(models),
                "latencyMs": elapsed_ms,
                "models": models,
            },
            status=200,
        )

    def _handle_push_to_ipad(self) -> None:
        payload = self._read_json_body()
        target = str(payload.get("target") or "").strip()
        timeout = float(payload.get("timeout") or 30.0)

        try:
            if payload.get("checkOnly"):
                res = push_to_ipad.check_target(target, timeout=timeout)
                self._send_json(res, status=200)
                return

            local_path, _ = self.ctx.resolve_local_source_for_push(payload)
            bundle = bool(payload.get("bundleDir", False))
            bundle_root = self.ctx.registered_bundle_root(
                local_path, str(payload.get("courseId") or "").strip()
            ) if bundle else None
            res = push_to_ipad.push_path(
                local_path,
                target,
                title=payload.get("title"),
                subject=str(payload.get("subject") or ""),
                timeout=timeout,
                mode=str(payload.get("mode") or "multipart"),
                bundle_dir=bundle,
                bundle_root=bundle_root,
                include_all_dir_files=bool(payload.get("includeAllDirFiles", False)),
                entry=(str(payload.get("entry") or "").strip() or None),
            )
            self._send_json(res, status=200)
        except push_to_ipad.PushError as exc:
            status = exc.status_code if exc.status_code and 400 <= exc.status_code < 600 else 502
            self._send_json(exc.to_dict(), status=status)


def _ai_model_sort_key(item: dict[str, Any]) -> tuple[int, str]:
    mid = str(item.get("id") or "").lower()
    demote = ("embedding", "embed", "whisper", "tts", "dall-e", "imagen", "moderation", "audio-preview", "transcribe", "aqa")
    if any(k in mid for k in demote):
        return (2, mid)
    prefer = (
        "gpt-5",
        "gpt-4.1",
        "gpt-4o",
        "o4",
        "o3",
        "gemini-3",
        "gemini-2.5",
        "gemini-2.0",
        "claude-opus",
        "claude-sonnet",
        "claude-4",
        "claude-3-7",
        "claude-3-5",
        "vision",
        "-vl",
        "qwen",
        "deepseek",
    )
    if any(k in mid for k in prefer):
        return (0, mid)
    return (1, mid)


def _parse_discovered_ai_models(payload: Any, provider: str) -> list[dict[str, Any]]:
    """统一解析 OpenAI / Gemini / Anthropic 模型列表响应并去重排序。"""
    raw_items: list[Any] = []
    if isinstance(payload, dict):
        if provider == "gemini" and isinstance(payload.get("models"), list):
            raw_items = payload["models"]
        elif isinstance(payload.get("data"), list):
            raw_items = payload["data"]
        elif isinstance(payload.get("models"), list):
            raw_items = payload["models"]
    elif isinstance(payload, list):
        raw_items = payload

    seen: set[str] = set()
    models: list[dict[str, Any]] = []

    for entry in raw_items:
        if isinstance(entry, str):
            mid = entry.strip()
            if not mid or mid in seen:
                continue
            seen.add(mid)
            models.append({"id": mid, "displayName": mid, "ownedBy": None})
            continue

        if not isinstance(entry, dict):
            continue

        if provider == "gemini":
            methods = entry.get("supportedGenerationMethods")
            if isinstance(methods, list) and methods and "generateContent" not in methods:
                continue
            raw_name = str(entry.get("name") or entry.get("id") or "").strip()
            mid = raw_name[len("models/") :] if raw_name.startswith("models/") else raw_name
            display_name = str(entry.get("displayName") or mid).strip() or mid
            owned_by = str(entry.get("owned_by") or "google").strip() or "google"
        elif provider == "anthropic":
            mid = str(entry.get("id") or "").strip()
            display_name = str(entry.get("display_name") or entry.get("displayName") or mid).strip() or mid
            owned_by = str(entry.get("owned_by") or "anthropic").strip() or "anthropic"
        else:
            mid = str(entry.get("id") or entry.get("name") or "").strip()
            display_name = str(entry.get("display_name") or entry.get("displayName") or mid).strip() or mid
            raw_owner = entry.get("owned_by") or entry.get("ownedBy")
            owned_by = str(raw_owner).strip() if raw_owner else None

        if not mid or mid in seen:
            continue
        seen.add(mid)
        models.append({"id": mid, "displayName": display_name, "ownedBy": owned_by})

    models.sort(key=_ai_model_sort_key)
    return models


def create_studio_server(
    *,
    host: str = "127.0.0.1",
    port: int = 8765,
    project_root: Path = PROJECT_ROOT,
    scratch_root: Path = DEFAULT_SCRATCH_ROOT,
    data_dir: Path = DEFAULT_DATA_DIR,
    quiet: bool = False,
) -> ThreadingHTTPServer:
    ctx = StudioContext(
        project_root=project_root,
        scratch_root=scratch_root,
        data_dir=data_dir,
        host=host,
        port=port,
    )
    server = ThreadingHTTPServer((host, port), StudioRequestHandler)
    actual_port = server.server_address[1]
    ctx.port = actual_port
    server.ctx = ctx  # type: ignore[attr-defined]
    server.quiet = quiet  # type: ignore[attr-defined]
    server.daemon_threads = True
    return server


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(
        prog="start_browser_studio.py",
        description="启动 Mac 浏览器版「墨页 Studio」本地服务（零第三方依赖）。",
    )
    parser.add_argument("--host", default="127.0.0.1", help="监听主机（默认 127.0.0.1）")
    parser.add_argument(
        "--port",
        type=int,
        default=int(os.environ.get("PORT", "8765")),
        help="监听端口（默认 8765）",
    )
    parser.add_argument(
        "--scratch-root",
        default=str(DEFAULT_SCRATCH_ROOT),
        help=f"自动扫描本地 HTML 课件的根目录（默认 {DEFAULT_SCRATCH_ROOT}）",
    )
    parser.add_argument(
        "--data-dir",
        default=str(DEFAULT_DATA_DIR),
        help=f"笔记与笔迹本地持久化目录（默认 {DEFAULT_DATA_DIR}）",
    )
    parser.add_argument("--open", action="store_true", help="启动后自动用默认浏览器打开墨页 Studio")
    parser.add_argument("--quiet", action="store_true", help="静默 HTTP 请求日志")
    args = parser.parse_args(argv)

    server = create_studio_server(
        host=args.host,
        port=args.port,
        project_root=PROJECT_ROOT,
        scratch_root=Path(args.scratch_root),
        data_dir=Path(args.data_dir),
        quiet=args.quiet,
    )
    url = f"http://{args.host}:{server.ctx.port}/"  # type: ignore[attr-defined]
    courses_count = len(server.ctx.scan_courses())  # type: ignore[attr-defined]
    _, bridge_label = resolve_bridge_script(PROJECT_ROOT)

    print(
        f"====================================================\n"
        f"  墨页（InkBridge）Mac 浏览器版 Studio 已启动\n"
        f"  访问地址：{url}\n"
        f"  课件目录：{server.ctx.scratch_root}（已索引 {courses_count} 份课件）\n"
        f"  数据落盘：{server.ctx.data_dir}\n"
        f"  注入桥源：{bridge_label}\n"
        f"  按 Ctrl+C 停止服务\n"
        f"====================================================",
        flush=True,
    )

    if args.open:
        try:
            webbrowser.open(url)
        except Exception:
            pass

    try:
        server.serve_forever()
    except KeyboardInterrupt:
        print("\n[墨页 Studio] 服务已安全停止。", flush=True)
    finally:
        server.server_close()
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
