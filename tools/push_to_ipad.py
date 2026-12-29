#!/usr/bin/env python3
"""
墨页（InkBridge）局域网课件推送工具（零第三方依赖，仅使用 Python 3 标准库）。

支持将单个 .html / .pdf / .zip 文件，或整个本地 HTML 课件目录（自动打包为干净 ZIP，
过滤 .DS_Store / __MACOSX / .git / node_modules 等无关文件）推送至：
  1. iPad 端「墨页」FlyingFox 局域网接收服务（http://<ipad-ip>:<port>/api/push）
  2. Mac 本机浏览器版「墨页 Studio」（http://127.0.0.1:8765/api/push）

也可以作为模块被 tools/start_browser_studio.py 直接导入调用。
"""

from __future__ import annotations

import argparse
import fnmatch
import html as html_lib
from html.parser import HTMLParser
import json
import mimetypes
import os
import re
import socket
import sys
import tempfile
import time
import urllib.error
import urllib.parse
import urllib.request
import uuid
import zipfile
from pathlib import Path
from typing import Any

SUPPORTED_SINGLE_EXTS = {".html", ".htm", ".pdf", ".zip"}
MANIFEST_FILENAME = "inkbridge-manifest.json"

# 打包本地课件目录时自动过滤的垃圾目录与文件模式
IGNORED_DIR_NAMES = {
    ".git",
    ".svn",
    ".hg",
    ".idea",
    ".vscode",
    ".scratch",
    ".studio-data",
    ".build",
    ".swiftpm",
    "__MACOSX",
    "__pycache__",
    "node_modules",
    ".venv",
    "venv",
    ".ppt_venv",
    "DerivedData",
}

IGNORED_FILE_PATTERNS = (
    ".DS_Store",
    "Thumbs.db",
    "desktop.ini",
    "._*",
    "*.pyc",
    "*.pyo",
    "*.swp",
    "*.swo",
    "*~",
    ".env",
    ".env.*",
)


class PushError(RuntimeError):
    """推送或连通性检查失败时抛出的结构化错误，附带中文排查建议。"""

    def __init__(self, message: str, hints: list[str] | None = None, status_code: int | None = None):
        super().__init__(message)
        self.message = message
        self.hints = hints or []
        self.status_code = status_code

    def to_dict(self) -> dict[str, Any]:
        return {
            "ok": False,
            "error": self.message,
            "statusCode": self.status_code,
            "hints": self.hints,
        }


def format_size(num_bytes: int) -> str:
    units = ["B", "KB", "MB", "GB"]
    val = float(max(0, num_bytes))
    for unit in units:
        if val < 1024.0 or unit == units[-1]:
            if unit == "B":
                return f"{int(val)} B"
            return f"{val:.2f} {unit}"
        val /= 1024.0
    return f"{num_bytes} B"


def normalize_target(raw_target: str) -> str:
    """规范化目标 URL，补全 http:// 并去掉尾部斜杠。"""
    target = (raw_target or "").strip()
    if not target:
        raise PushError(
            "未指定推送目标地址（--target）。",
            hints=[
                "请传入 iPad 局域网地址，例如：--target http://192.168.1.25:8421",
                "或推送至本机浏览器版：--target http://127.0.0.1:8765",
            ],
        )
    if not re.match(r"^https?://", target, re.IGNORECASE):
        target = "http://" + target
    parsed = urllib.parse.urlparse(target)
    if not parsed.netloc:
        raise PushError(
            f"目标地址格式无效：{raw_target}",
            hints=["正确格式示例：http://192.168.1.25:8421 或 http://127.0.0.1:8765"],
        )
    # 若用户传了 /api/push 或 /api/info，自动收敛为基础地址
    path = parsed.path.rstrip("/")
    for suffix in ("/api/push", "/api/info"):
        if path.endswith(suffix):
            path = path[: -len(suffix)]
            break
    base = urllib.parse.urlunparse((parsed.scheme, parsed.netloc, path, "", "", ""))
    return base.rstrip("/")


def is_ignored_name(name: str, is_dir: bool = False) -> bool:
    if is_dir and name in IGNORED_DIR_NAMES:
        return True
    if name in IGNORED_DIR_NAMES:
        return True
    for pat in IGNORED_FILE_PATTERNS:
        if fnmatch.fnmatch(name, pat):
            return True
    return False


def extract_html_title(html_path: Path) -> str | None:
    """从 HTML 文件前 16KB 快速提取 <title> 文本。"""
    try:
        raw = html_path.read_bytes()[:16384]
        text = raw.decode("utf-8", errors="ignore")
        m = re.search(r"<title[^>]*>(.*?)</title>", text, re.IGNORECASE | re.DOTALL)
        if m:
            title = html_lib.unescape(re.sub(r"\s+", " ", m.group(1)).strip())
            if title:
                return title[:120]
    except OSError:
        return None
    return None


def find_entry_html_in_dir(dir_path: Path) -> Path | None:
    """在本地课件目录中优先定位 index.html 或顶层/浅层 HTML 文件。"""
    for candidate in ("index.html", "index.htm"):
        p = dir_path / candidate
        if p.is_file():
            return p
    top_htmls = sorted(
        p for p in dir_path.iterdir()
        if p.is_file() and p.suffix.lower() in {".html", ".htm"} and not is_ignored_name(p.name)
    )
    if top_htmls:
        return top_htmls[0]
    for root, dirs, files in os.walk(dir_path):
        dirs[:] = sorted(d for d in dirs if not is_ignored_name(d, is_dir=True))
        for fname in sorted(files):
            if is_ignored_name(fname):
                continue
            if Path(fname).suffix.lower() in {".html", ".htm"}:
                return Path(root) / fname
    return None


def inspect_zip_file(zip_path: Path) -> dict[str, Any]:
    """校验 ZIP 归档合法性并统计文件数与入口 HTML。"""
    try:
        with zipfile.ZipFile(zip_path, "r") as zf:
            bad = zf.testzip()
            if bad is not None:
                raise PushError(
                    f"ZIP 压缩包已损坏（CRC 校验失败：{bad}）。",
                    hints=["请重新压缩该课件目录，或直接传入原始文件夹路径由本工具自动打包。"],
                )
            entries = [info.filename for info in zf.infolist() if not info.is_dir()]
            html_entries = [e for e in entries if e.lower().endswith((".html", ".htm"))]
            return {
                "fileCount": len(entries),
                "htmlEntries": html_entries[:10],
                "hasHtml": len(html_entries) > 0,
            }
    except zipfile.BadZipFile as exc:
        raise PushError(
            f"不是有效的 ZIP 文件：{zip_path.name}",
            hints=["请确认文件扩展名与真实格式一致，或直接传入课件目录路径。"],
        ) from exc


_CSS_COMMENT_RE = re.compile(r"/\*.*?\*/", re.DOTALL)
_CSS_URL_RE = re.compile(r"""url\(\s*(?:"([^"]+)"|'([^']+)'|([^)'"\s]+))\s*\)""", re.IGNORECASE)
_CSS_IMPORT_RE = re.compile(
    r"""@import\s+(?:url\(\s*)?(?:"([^"]+)"|'([^']+)'|([^)'"\s;]+))""",
    re.IGNORECASE,
)

# 词法级 JS 扫描器中，紧跟在这些关键字或标点之后的 "/" 视为正则字面量而非除法运算符
_JS_REGEX_PREV_KEYWORDS = {
    "return",
    "case",
    "throw",
    "in",
    "of",
    "typeof",
    "void",
    "delete",
    "instanceof",
    "new",
    "do",
    "else",
    "yield",
    "await",
}
_JS_REGEX_PREV_PUNCTS = {
    "(",
    "[",
    "{",
    ",",
    ";",
    ":",
    "=",
    "!",
    "&",
    "|",
    "?",
    "+",
    "-",
    "*",
    "%",
    "^",
    "~",
    "<",
    ">",
}

_SKIP_LINK_RELS = {
    "canonical",
    "alternate",
    "prev",
    "next",
    "author",
    "license",
    "dns-prefetch",
    "preconnect",
}


def _normalize_local_ref(raw_ref: str) -> str | None:
    ref = html_lib.unescape((raw_ref or "").strip())
    if not ref:
        return None
    low = ref.lower()
    if low.startswith(("#", "data:", "blob:", "javascript:", "mailto:", "tel:", "http://", "https://", "//", "about:")):
        return None
    # 剥离 ?query 与 #hash
    ref = ref.split("#", 1)[0].split("?", 1)[0].strip()
    if not ref or ref.startswith("/"):
        return None
    return urllib.parse.unquote(ref)


def _strip_css_comments(css_text: str) -> str:
    return _CSS_COMMENT_RE.sub("", css_text)


def _extract_css_refs(css_text: str) -> list[str]:
    clean = _strip_css_comments(css_text)
    refs: list[str] = []
    for m in _CSS_URL_RE.finditer(clean):
        val = m.group(1) or m.group(2) or m.group(3) or ""
        norm = _normalize_local_ref(val)
        if norm:
            refs.append(norm)
    for m in _CSS_IMPORT_RE.finditer(clean):
        val = m.group(1) or m.group(2) or m.group(3) or ""
        norm = _normalize_local_ref(val)
        if norm:
            refs.append(norm)
    return refs


def _unescape_js_string(raw: str) -> str:
    """解码 JS 字符串字面量中的常见反斜杠转义，确保路径与源码一致。"""
    if "\\" not in raw:
        return raw
    out: list[str] = []
    i = 0
    n = len(raw)
    simple = {"n": "\n", "r": "\r", "t": "\t", "\\": "\\", "'": "'", '"': '"', "`": "`", "/": "/"}
    while i < n:
        ch = raw[i]
        if ch == "\\" and i + 1 < n:
            nxt = raw[i + 1]
            if nxt == "\n":
                i += 2
                continue
            if nxt == "\r":
                i += 3 if (i + 2 < n and raw[i + 2] == "\n") else 2
                continue
            if nxt in simple:
                out.append(simple[nxt])
                i += 2
                continue
            if nxt == "x" and i + 3 < n:
                try:
                    out.append(chr(int(raw[i + 2 : i + 4], 16)))
                    i += 4
                    continue
                except ValueError:
                    pass
            if nxt == "u":
                if i + 2 < n and raw[i + 2] == "{":
                    end_brace = raw.find("}", i + 3)
                    if end_brace != -1:
                        try:
                            out.append(chr(int(raw[i + 3 : end_brace], 16)))
                            i = end_brace + 1
                            continue
                        except ValueError:
                            pass
                elif i + 5 < n:
                    try:
                        out.append(chr(int(raw[i + 2 : i + 6], 16)))
                        i += 6
                        continue
                    except ValueError:
                        pass
            out.append(nxt)
            i += 2
            continue
        out.append(ch)
        i += 1
    return "".join(out)


def _tokenize_js(js_text: str) -> list[tuple[str, str]]:
    """
    词法级 JS/ESM 扫描器：
    - 完整跳过 // 单行注释与 /* ... */ 块注释
    - 将 '...' 与 "..." 识别为独立 string 词元（绝不把字符串内文本误解析为代码关键字）
    - 将模板字符串 `...` 文本段识别为 template 词元，仅对 ${ ... } 内嵌表达式递归词法扫描
    - 正确识别正则表达式字面量 /.../flags，避免内部引号导致状态错乱
    """
    tokens: list[tuple[str, str]] = []
    n = len(js_text)
    i = 0
    # 维护模板字符串 ${ ... } 嵌套栈，记录进入插值时的花括号深度
    template_expr_brace_stack: list[int] = []
    brace_depth = 0

    def prev_allows_regex() -> bool:
        if not tokens:
            return True
        p_kind, p_val = tokens[-1]
        if p_kind == "punct":
            return p_val in _JS_REGEX_PREV_PUNCTS
        if p_kind == "ident":
            return p_val in _JS_REGEX_PREV_KEYWORDS
        return False

    def scan_template_tail(start_idx: int) -> int:
        """从模板字符串内容起始处扫描，直到遇到闭合反引号或 ${ 插值起点。"""
        j = start_idx
        buf: list[str] = []
        while j < n:
            ch = js_text[j]
            if ch == "\\" and j + 1 < n:
                buf.append(js_text[j : j + 2])
                j += 2
                continue
            if ch == "`":
                tokens.append(("template", "".join(buf)))
                return j + 1
            if ch == "$" and j + 1 < n and js_text[j + 1] == "{":
                tokens.append(("template", "".join(buf)))
                template_expr_brace_stack.append(brace_depth)
                tokens.append(("punct", "${"))
                return j + 2
            buf.append(ch)
            j += 1
        tokens.append(("template", "".join(buf)))
        return n

    while i < n:
        ch = js_text[i]

        # 跳过空白（含多行换行）
        if ch.isspace():
            i += 1
            continue

        # 注释或正则或除号
        if ch == "/":
            if i + 1 < n and js_text[i + 1] == "/":
                end = js_text.find("\n", i + 2)
                i = n if end == -1 else end + 1
                continue
            if i + 1 < n and js_text[i + 1] == "*":
                end = js_text.find("*/", i + 2)
                i = n if end == -1 else end + 2
                continue
            if prev_allows_regex():
                j = i + 1
                in_class = False
                while j < n:
                    rc = js_text[j]
                    if rc == "\\" and j + 1 < n:
                        j += 2
                        continue
                    if rc == "[":
                        in_class = True
                    elif rc == "]":
                        in_class = False
                    elif rc == "/" and not in_class:
                        j += 1
                        while j < n and js_text[j].isalpha():
                            j += 1
                        break
                    elif rc in ("\r", "\n"):
                        # 非法未闭合正则，退回为普通除号
                        j = i + 1
                        break
                    j += 1
                if j > i + 1:
                    tokens.append(("regex", js_text[i:j]))
                    i = j
                    continue
            tokens.append(("punct", "/"))
            i += 1
            continue

        # 单/双引号字符串字面量
        if ch in ("'", '"'):
            quote = ch
            j = i + 1
            while j < n:
                sc = js_text[j]
                if sc == "\\" and j + 1 < n:
                    j += 2
                    continue
                if sc == quote:
                    break
                if sc in ("\r", "\n"):
                    break
                j += 1
            raw_content = js_text[i + 1 : j]
            tokens.append(("string", _unescape_js_string(raw_content)))
            i = j + 1 if (j < n and js_text[j] == quote) else j
            continue

        # 模板字符串 `...`
        if ch == "`":
            i = scan_template_tail(i + 1)
            continue

        # 模板插值结束 `}` -> 续扫模板剩余内容
        if ch == "}":
            if template_expr_brace_stack and brace_depth == template_expr_brace_stack[-1]:
                template_expr_brace_stack.pop()
                tokens.append(("punct", "}"))
                i = scan_template_tail(i + 1)
                continue
            brace_depth = max(0, brace_depth - 1)
            tokens.append(("punct", "}"))
            i += 1
            continue

        if ch == "{":
            brace_depth += 1
            tokens.append(("punct", "{"))
            i += 1
            continue

        # 标识符与关键字
        if ch.isalpha() or ch in ("_", "$"):
            j = i + 1
            while j < n and (js_text[j].isalnum() or js_text[j] in ("_", "$")):
                j += 1
            tokens.append(("ident", js_text[i:j]))
            i = j
            continue

        # 数字字面量
        if ch.isdigit():
            j = i + 1
            while j < n and (js_text[j].isalnum() or js_text[j] in (".", "_")):
                j += 1
            tokens.append(("number", js_text[i:j]))
            i = j
            continue

        # 其余单字符标点
        tokens.append(("punct", ch))
        i += 1

    return tokens


def _extract_js_refs(js_text: str) -> list[str]:
    """
    基于词法级 JS 扫描器提取全部真实 ES Module 相对路径依赖：
    - 支持多行 import { \\n draw \\n } from './draw.js'
    - 支持 import x, { a } from '...'、import * as ns from '...'、import './side.js'
    - 支持 export { ... } from '...'、export * from '...'、export * as ns from '...'
    - 支持动态 import('./mod.js') 与 new URL('./worker.js', import.meta.url)
    - 彻底忽略注释、普通字符串（如 "import './example.js'"）、模板文本与正则字面量中的假语句
    """
    tokens = _tokenize_js(js_text)
    refs: list[str] = []
    n = len(tokens)

    def add_spec(raw_spec: str) -> None:
        raw = (raw_spec or "").strip()
        if not raw.startswith(("./", "../")):
            return
        norm = _normalize_local_ref(raw)
        if norm:
            refs.append(norm)

    def scan_clause_until_from(start_idx: int) -> tuple[str | None, int]:
        """扫描合法 import/export 从句（支持任意换行与花括号块）直到 from 'spec'。"""
        j = start_idx
        depth = 0
        while j < n:
            kind, val = tokens[j]
            if kind == "punct":
                if val == "{":
                    depth += 1
                elif val == "}":
                    depth -= 1
                    if depth < 0:
                        return None, j
                elif depth == 0 and val in (";", "(", ")", "[", "]", "=", "=>"):
                    return None, j
            elif depth == 0 and kind == "ident" and val == "from":
                if j + 1 < n and tokens[j + 1][0] == "string":
                    return tokens[j + 1][1], j + 2
                return None, j + 1
            elif depth == 0 and kind == "ident" and val in ("import", "export", "function", "class", "const", "let", "var", "return"):
                return None, j
            j += 1
        return None, j

    i = 0
    while i < n:
        kind, val = tokens[i]
        is_member_access = i > 0 and tokens[i - 1] == ("punct", ".")

        # 1. import 语法（静态多行 import / 副作用 import / 动态 import()）
        if kind == "ident" and val == "import" and not is_member_access:
            if i + 1 < n:
                nxt_kind, nxt_val = tokens[i + 1]
                # import.meta -> 跳过
                if nxt_kind == "punct" and nxt_val == ".":
                    i += 2
                    continue
                # 动态 import('./mod.js')
                if nxt_kind == "punct" and nxt_val == "(":
                    if (
                        i + 3 < n
                        and tokens[i + 2][0] == "string"
                        and tokens[i + 3][0] == "punct"
                        and tokens[i + 3][1] in (")", ",")
                    ):
                        add_spec(tokens[i + 2][1])
                        i += 4
                        continue
                    i += 2
                    continue
                # 副作用 import './side.js'
                if nxt_kind == "string":
                    add_spec(nxt_val)
                    i += 2
                    continue
                # 静态多行 import ... from './mod.js'
                spec, next_i = scan_clause_until_from(i + 1)
                if spec is not None:
                    add_spec(spec)
                    i = next_i
                    continue

        # 2. export 转发语法（export { ... } from '...' / export * from '...' / export * as ns from '...'）
        elif kind == "ident" and val == "export" and not is_member_access:
            if i + 1 < n and (
                tokens[i + 1] == ("punct", "*")
                or tokens[i + 1] == ("punct", "{")
                or (tokens[i + 1] == ("ident", "type") and i + 2 < n and tokens[i + 2] in (("punct", "*"), ("punct", "{")))
            ):
                spec, next_i = scan_clause_until_from(i + 1)
                if spec is not None:
                    add_spec(spec)
                    i = next_i
                    continue

        # 3. new URL('./worker.js', import.meta.url)
        elif (
            kind == "ident"
            and val == "new"
            and not is_member_access
            and i + 9 < n
            and tokens[i + 1] == ("ident", "URL")
            and tokens[i + 2] == ("punct", "(")
            and tokens[i + 3][0] == "string"
            and tokens[i + 4] == ("punct", ",")
            and tokens[i + 5] == ("ident", "import")
            and tokens[i + 6] == ("punct", ".")
            and tokens[i + 7] == ("ident", "meta")
            and tokens[i + 8] == ("punct", ".")
            and tokens[i + 9] == ("ident", "url")
        ):
            add_spec(tokens[i + 3][1])
            i += 10
            continue

        i += 1

    return refs


def _parse_srcset_refs(srcset: str) -> list[str]:
    refs: list[str] = []
    for item in (srcset or "").split(","):
        parts = item.strip().split()
        if parts:
            norm = _normalize_local_ref(parts[0])
            if norm:
                refs.append(norm)
    return refs


class _HTMLAssetRefParser(HTMLParser):
    """基于标准库 HTMLParser 的本地资源提取器：天然跳过 HTML 注释并提取同一标签的全部资源属性。"""

    def __init__(self) -> None:
        super().__init__(convert_charrefs=True)
        self.refs: list[str] = []
        self._in_style = False
        self._style_chunks: list[str] = []
        self._in_script = False
        self._script_chunks: list[str] = []

    def _add(self, raw_val: str | None) -> None:
        if not raw_val:
            return
        norm = _normalize_local_ref(raw_val)
        if norm:
            self.refs.append(norm)

    def handle_starttag(self, tag: str, attrs: list[tuple[str, str | None]]) -> None:
        t = tag.lower()
        attr_map: dict[str, str] = {}
        for k, v in attrs:
            if k and v is not None:
                attr_map[k.lower()] = v

        if "style" in attr_map:
            self.refs.extend(_extract_css_refs(attr_map["style"]))

        if t == "style":
            self._in_style = True
            self._style_chunks = []
            return

        if t == "script":
            src = attr_map.get("src")
            if src:
                self._add(src)
            else:
                self._in_script = True
                self._script_chunks = []
            return

        if t == "link":
            rel_tokens = set(attr_map.get("rel", "").lower().split())
            if rel_tokens and rel_tokens.issubset(_SKIP_LINK_RELS):
                return
            self._add(attr_map.get("href"))
            return

        if t == "video":
            self._add(attr_map.get("poster"))
            self._add(attr_map.get("src"))
            return

        if t in ("img", "source"):
            self._add(attr_map.get("src"))
            if "srcset" in attr_map:
                self.refs.extend(_parse_srcset_refs(attr_map["srcset"]))
            return

        if t in ("audio", "embed", "iframe", "track"):
            self._add(attr_map.get("src"))
            return

        if t == "object":
            self._add(attr_map.get("data"))
            return

        if t == "image":
            self._add(attr_map.get("href"))
            self._add(attr_map.get("xlink:href"))
            return

    def handle_endtag(self, tag: str) -> None:
        t = tag.lower()
        if t == "style" and self._in_style:
            self._in_style = False
            self.refs.extend(_extract_css_refs("".join(self._style_chunks)))
            self._style_chunks = []
        elif t == "script" and self._in_script:
            self._in_script = False
            self.refs.extend(_extract_js_refs("".join(self._script_chunks)))
            self._script_chunks = []

    def handle_data(self, data: str) -> None:
        if self._in_style:
            self._style_chunks.append(data)
        elif self._in_script:
            self._script_chunks.append(data)

    def handle_comment(self, data: str) -> None:
        # 显式忽略 HTML 注释，杜绝将注释中的废弃图片/脚本打进依赖包
        return


def _extract_html_refs(html_text: str) -> list[str]:
    parser = _HTMLAssetRefParser()
    parser.feed(html_text)
    parser.close()
    return parser.refs


def collect_html_local_dependencies(
    html_path: Path,
    root_dir: Path | None = None,
    *,
    max_depth: int = 8,
    max_files: int = 512,
) -> list[Path]:
    """
    以指定 HTML 文件为起点，仅收集其自身及真实引用的本地相对静态资源
    （支持 HTML 多属性如 video poster+src、嵌套 CSS url()/@import、ES Module JS/MJS 静态依赖，
    天然跳过 HTML/CSS/JS 注释），严格限定在 root_dir 目录边界内，
    绝不夹带同目录无关文件（如 other.txt 或未引用的其他 HTML）。
    """
    entry = html_path.resolve()
    base = (root_dir or entry.parent).resolve()
    if not entry.is_file():
        raise PushError(f"找不到 HTML 入口文件：{entry}")

    visited: dict[Path, int] = {entry: 0}
    queue: list[tuple[Path, int]] = [(entry, 0)]
    ordered: list[Path] = [entry]

    while queue and len(ordered) < max_files:
        cur_file, depth = queue.pop(0)
        if depth >= max_depth:
            continue
        ext = cur_file.suffix.lower()
        if ext not in {".html", ".htm", ".css", ".js", ".mjs"}:
            continue
        try:
            text = cur_file.read_text(encoding="utf-8", errors="ignore")
        except OSError:
            continue

        if ext in {".html", ".htm"}:
            raw_refs = _extract_html_refs(text)
        elif ext == ".css":
            raw_refs = _extract_css_refs(text)
        else:
            raw_refs = _extract_js_refs(text)

        for ref in raw_refs:
            candidate = (cur_file.parent / ref).resolve()
            if candidate in visited:
                continue
            if candidate.is_symlink() or not candidate.is_file():
                continue
            if is_ignored_name(candidate.name, is_dir=False):
                continue
            try:
                rel_parts = candidate.relative_to(base).parts
            except ValueError:
                continue
            if any(is_ignored_name(part, is_dir=True) for part in rel_parts[:-1]):
                continue
            visited[candidate] = depth + 1
            ordered.append(candidate)
            if len(ordered) >= max_files:
                break
            if candidate.suffix.lower() in {".css", ".html", ".htm", ".js", ".mjs"}:
                queue.append((candidate, depth + 1))

    return ordered


def _build_manifest_bytes(
    *,
    entry_rel: str,
    title: str | None = None,
    bundle_mode: str = "html-dependencies",
    files: list[str] | None = None,
) -> bytes:
    payload: dict[str, Any] = {
        "schemaVersion": 1,
        "entryRelativePath": entry_rel,
        "entry": entry_rel,
        "bundleMode": bundle_mode,
    }
    if title:
        payload["title"] = title
    if files is not None:
        payload["files"] = files
    return json.dumps(payload, ensure_ascii=False, indent=2).encode("utf-8")


def pack_html_with_dependencies_to_zip(
    html_path: Path,
    output_zip: Path | None = None,
    *,
    root_dir: Path | None = None,
    title: str | None = None,
) -> tuple[Path, dict[str, Any]]:
    """
    将单个 HTML 文件及其真实本地静态依赖打包为干净 ZIP，并写入 inkbridge-manifest.json
    明确声明 entryRelativePath，避免携带同目录无关文件或误打开 index.html。
    """
    entry = html_path.resolve()
    base = (root_dir or entry.parent).resolve()
    if not entry.is_file():
        raise PushError(f"找不到 HTML 文件：{entry}")

    entry_rel = entry.relative_to(base).as_posix()
    deps = collect_html_local_dependencies(entry, base)

    if output_zip is None:
        tmp_dir = Path(tempfile.mkdtemp(prefix="inkbridge_pack_"))
        safe_name = re.sub(r"[^\w\u4e00-\u9fff.-]+", "_", entry.stem).strip("_") or "courseware"
        output_zip = tmp_dir / f"{safe_name}.zip"

    included_files: list[str] = []
    total_raw_bytes = 0
    html_files: list[str] = []

    with zipfile.ZipFile(output_zip, "w", compression=zipfile.ZIP_DEFLATED, compresslevel=6) as zf:
        for file_path in deps:
            if file_path.resolve() == output_zip.resolve():
                continue
            rel_posix = file_path.relative_to(base).as_posix()
            if rel_posix == MANIFEST_FILENAME:
                continue
            zf.write(file_path, arcname=rel_posix)
            included_files.append(rel_posix)
            try:
                total_raw_bytes += file_path.stat().st_size
            except OSError:
                pass
            if file_path.suffix.lower() in {".html", ".htm"}:
                html_files.append(rel_posix)

        manifest_bytes = _build_manifest_bytes(
            entry_rel=entry_rel,
            title=title or extract_html_title(entry) or entry.stem,
            bundle_mode="html-dependencies",
            files=included_files,
        )
        zf.writestr(MANIFEST_FILENAME, manifest_bytes)

    stats = {
        "fileCount": len(included_files),
        "skippedCount": 0,
        "rawBytes": total_raw_bytes,
        "zipBytes": output_zip.stat().st_size,
        "htmlFiles": html_files,
        "hasHtml": len(html_files) > 0,
        "entryRelativePath": entry_rel,
        "bundleMode": "html-dependencies",
        "includedFiles": included_files,
    }
    return output_zip, stats


def pack_directory_to_zip(
    dir_path: Path,
    output_zip: Path | None = None,
    *,
    entry_rel: str | None = None,
) -> tuple[Path, dict[str, Any]]:
    """
    将本地 HTML 课件目录打包为干净的 ZIP 文件。
    自动过滤 .DS_Store / __MACOSX / .git / node_modules 等无关文件，避免污染课件包。
    若传入 entry_rel，则在包根写入 inkbridge-manifest.json 显式标注入口 HTML。
    """
    if not dir_path.is_dir():
        raise PushError(f"目录不存在：{dir_path}")

    if output_zip is None:
        tmp_dir = Path(tempfile.mkdtemp(prefix="inkbridge_pack_"))
        safe_name = re.sub(r"[^\w\u4e00-\u9fff.-]+", "_", dir_path.name).strip("_") or "courseware"
        output_zip = tmp_dir / f"{safe_name}.zip"

    normalized_entry: str | None = None
    if entry_rel:
        clean_entry = entry_rel.replace("\\", "/").lstrip("/")
        cand = (dir_path / clean_entry).resolve()
        try:
            cand.relative_to(dir_path.resolve())
        except ValueError as exc:
            raise PushError(f"指定的入口文件不在目录内：{entry_rel}") from exc
        if not cand.is_file():
            raise PushError(f"指定的入口文件不存在：{entry_rel}")
        normalized_entry = cand.relative_to(dir_path.resolve()).as_posix()

    included_files: list[str] = []
    skipped_count = 0
    total_raw_bytes = 0
    html_files: list[str] = []

    with zipfile.ZipFile(output_zip, "w", compression=zipfile.ZIP_DEFLATED, compresslevel=6) as zf:
        for root, dirs, files in os.walk(dir_path):
            original_dir_count = len(dirs)
            dirs[:] = sorted(d for d in dirs if not is_ignored_name(d, is_dir=True))
            skipped_count += original_dir_count - len(dirs)

            root_path = Path(root)
            for fname in sorted(files):
                if is_ignored_name(fname, is_dir=False):
                    skipped_count += 1
                    continue
                full_path = root_path / fname
                if full_path.is_symlink() or not full_path.is_file():
                    skipped_count += 1
                    continue
                # 防止把输出 ZIP 自身打包进去
                if full_path.resolve() == output_zip.resolve():
                    continue
                rel_posix = full_path.relative_to(dir_path).as_posix()
                if normalized_entry and rel_posix == MANIFEST_FILENAME:
                    continue
                zf.write(full_path, arcname=rel_posix)
                included_files.append(rel_posix)
                try:
                    total_raw_bytes += full_path.stat().st_size
                except OSError:
                    pass
                if full_path.suffix.lower() in {".html", ".htm"}:
                    html_files.append(rel_posix)

        if normalized_entry:
            entry_file_path = dir_path / normalized_entry
            zf.writestr(
                MANIFEST_FILENAME,
                _build_manifest_bytes(
                    entry_rel=normalized_entry,
                    title=extract_html_title(entry_file_path) or entry_file_path.stem,
                    bundle_mode="full-directory",
                    files=included_files,
                ),
            )

    if not included_files:
        try:
            output_zip.unlink(missing_ok=True)
        except OSError:
            pass
        raise PushError(
            f"目录「{dir_path}」过滤垃圾文件后为空，无可推送内容。",
            hints=["请确认传入的是包含 .html 课件及资源的有效目录。"],
        )

    stats = {
        "fileCount": len(included_files),
        "skippedCount": skipped_count,
        "rawBytes": total_raw_bytes,
        "zipBytes": output_zip.stat().st_size,
        "htmlFiles": html_files,
        "hasHtml": len(html_files) > 0,
        "entryRelativePath": normalized_entry,
        "bundleMode": "full-directory",
    }
    return output_zip, stats


def _diagnose_url_error(target: str, exc: Exception) -> PushError:
    parsed = urllib.parse.urlparse(target)
    host = parsed.hostname or target
    port = parsed.port or (443 if parsed.scheme == "https" else 80)
    reason = getattr(exc, "reason", exc)

    if isinstance(reason, socket.timeout) or isinstance(exc, TimeoutError):
        return PushError(
            f"连接超时：无法在规定时间内访问 {target}",
            hints=[
                f"确认目标设备（{host}:{port}）与当前 Mac 位于同一局域网 Wi-Fi，且未开启客户端隔离。",
                "若目标为 iPad，请确认「墨页」App 正处于前台运行且已打开「局域网接收」开关，屏幕未自动锁屏。",
                "可在 iPad「设置 → 隐私与安全性 → 本地网络」确认已允许「墨页」访问本地网络。",
            ],
        )

    if isinstance(reason, ConnectionRefusedError) or "Connection refused" in str(reason):
        is_local = host in {"127.0.0.1", "localhost", "::1"}
        if is_local:
            hints = [
                f"本机端口 {port} 未监听。请先启动浏览器版服务：python3 tools/start_browser_studio.py --port {port}",
                "若要推送到 iPad，请使用 --target http://<iPad局域网IP>:8421。",
            ]
        else:
            hints = [
                f"目标主机 {host} 拒绝了端口 {port} 的连接。",
                "请在 iPad「墨页」书架右上角点击「局域网接收」，核对屏幕上显示的最新 IP 与端口号。",
            ]
        return PushError(f"连接被拒绝：{target}", hints=hints)

    if isinstance(reason, socket.gaierror):
        return PushError(
            f"无法解析目标主机地址：{host}",
            hints=[
                "请检查 IP 地址或域名拼写是否正确（例如 192.168.1.25:8421）。",
                "如使用 .local 域名（Bonjour），请确保 Mac 与 iPad 在同一子网并开启 mDNS。",
            ],
        )

    return PushError(
        f"网络请求失败（{target}）：{reason}",
        hints=[
            "先运行 --check 验证目标服务是否在线。",
            "检查本地代理环境变量（http_proxy / https_proxy）是否拦截了局域网地址。",
        ],
    )


def _open_without_proxy(req: urllib.request.Request, timeout: float):
    """直连局域网 / 本机地址，避免系统代理环境变量劫持 LAN 请求。"""
    opener = urllib.request.build_opener(urllib.request.ProxyHandler({}))
    return opener.open(req, timeout=timeout)


def check_target(target_url: str, timeout: float = 10.0) -> dict[str, Any]:
    """探测目标服务 GET /api/info 连通性与元信息。"""
    base = normalize_target(target_url)
    info_url = f"{base}/api/info"
    req = urllib.request.Request(
        info_url,
        method="GET",
        headers={
            "Accept": "application/json",
            "User-Agent": "InkBridge-PushCLI/1.0",
        },
    )
    t0 = time.monotonic()
    try:
        with _open_without_proxy(req, timeout=timeout) as resp:
            elapsed_ms = round((time.monotonic() - t0) * 1000.0, 1)
            body = resp.read().decode("utf-8", errors="replace")
            status = resp.status
    except urllib.error.HTTPError as exc:
        err_body = exc.read().decode("utf-8", errors="replace")[:300]
        raise PushError(
            f"目标服务返回异常状态码 HTTP {exc.code}（{info_url}）",
            hints=[
                f"服务端返回：{err_body}" if err_body else "请确认目标端口运行的是墨页接收服务而非其他应用。",
                "若目标是旧版本服务，请检查 iPad App 是否已更新到最新版本。",
            ],
            status_code=exc.code,
        ) from exc
    except Exception as exc:
        raise _diagnose_url_error(base, exc) from exc

    try:
        payload = json.loads(body) if body.strip() else {}
    except json.JSONDecodeError:
        payload = {"raw": body[:300]}

    return {
        "ok": True,
        "target": base,
        "endpoint": info_url,
        "statusCode": status,
        "latencyMs": elapsed_ms,
        "info": payload,
    }


def _build_multipart_body(
    fields: dict[str, str],
    file_field: str,
    filename: str,
    file_bytes: bytes,
    content_type: str,
) -> tuple[bytes, str]:
    boundary = f"----InkBridgeBoundary{uuid.uuid4().hex}"
    chunks: list[bytes] = []

    for key, val in fields.items():
        if val is None or val == "":
            continue
        chunks.append(f"--{boundary}\r\n".encode("ascii"))
        chunks.append(f'Content-Disposition: form-data; name="{key}"\r\n\r\n'.encode("utf-8"))
        chunks.append(val.encode("utf-8"))
        chunks.append(b"\r\n")

    # 遵循 WHATWG multipart/form-data 规范直接保留 UTF-8 文件名（仅清洗引号与换行，兼容 FlyingFox 与浏览器 FormData）
    safe_utf8_filename = filename.replace("\\", "_").replace('"', "'").replace("\r", "").replace("\n", "") or "courseware"

    chunks.append(f"--{boundary}\r\n".encode("ascii"))
    chunks.append(
        (
            f'Content-Disposition: form-data; name="{file_field}"; '
            f'filename="{safe_utf8_filename}"\r\n'
        ).encode("utf-8")
    )
    chunks.append(f"Content-Type: {content_type}\r\n\r\n".encode("ascii"))
    chunks.append(file_bytes)
    chunks.append(f"\r\n--{boundary}--\r\n".encode("ascii"))

    return b"".join(chunks), f"multipart/form-data; boundary={boundary}"


def _ascii_safe_header(value: str) -> str:
    """HTTP 头值仅允许 Latin-1；含非 ASCII 中文字符时自动采用 percent-encoding。"""
    try:
        value.encode("ascii")
        return value
    except UnicodeEncodeError:
        return urllib.parse.quote(value, safe="")


def push_path(
    source: str | Path,
    target_url: str,
    *,
    title: str | None = None,
    subject: str | None = None,
    timeout: float = 30.0,
    mode: str = "multipart",
    bundle_dir: bool = False,
    include_all_dir_files: bool = False,
    entry: str | None = None,
    bundle_root: Path | None = None,
    log_fn: Any = None,
) -> dict[str, Any]:
    """
    核心推送函数：支持单文件（.html/.htm/.pdf/.zip）或目录自动打包后推送至 /api/push。
    - 当对单个 HTML 文件设置 bundle_dir=True（且 include_all_dir_files=False）时，
      仅打包该 HTML 与其真实引用的本地静态资源，并附带 inkbridge-manifest.json 显式声明入口，
      不夹带同目录无关文件。
    - 当用户明确传入整个目录，或显式设置 include_all_dir_files=True 时，打包整个过滤后的目录并保留入口声明。
    """
    def emit(msg: str) -> None:
        if callable(log_fn):
            log_fn(msg)

    base = normalize_target(target_url)
    src = Path(source).expanduser().resolve()
    if not src.exists():
        raise PushError(
            f"找不到要推送的文件或目录：{src}",
            hints=["请检查路径拼写是否正确，或将文件拖入终端获取绝对路径。"],
        )

    tmp_dir_to_cleanup: Path | None = None
    pack_stats: dict[str, Any] | None = None
    resolved_entry: str | None = (entry or "").strip() or None

    try:
        if bundle_dir and src.is_file() and src.suffix.lower() in {".html", ".htm"}:
            inferred_title = title or extract_html_title(src) or src.stem
            # 从 Studio 转发 ZIP/目录课件时，入口可位于 pages/，引用的 assets/ 在同级目录。
            # 始终以已登记的包根为界，清单、请求头和实际归档路径使用同一个相对入口。
            src_dir = bundle_root.resolve() if bundle_root is not None else src.parent
            try:
                resolved_entry = src.relative_to(src_dir).as_posix()
            except ValueError as exc:
                raise PushError("HTML 入口不属于当前课件包。") from exc
            if include_all_dir_files:
                emit(f"[墨页推送] 正在打包整个课件目录（显式入口：{resolved_entry}）：{src_dir}")
                upload_path, pack_stats = pack_directory_to_zip(src_dir, entry_rel=resolved_entry)
                upload_filename = f"{src_dir.name}.zip"
                source_kind = "directory-bundle"
            else:
                emit(f"[墨页推送] 正在解析并打包 HTML 及其本地依赖（入口：{resolved_entry}）：{src.name}")
                upload_path, pack_stats = pack_html_with_dependencies_to_zip(src, root_dir=src_dir, title=inferred_title)
                upload_filename = f"{src.stem}.zip"
                source_kind = "html-dependencies"
            tmp_dir_to_cleanup = upload_path.parent
            resolved_title = inferred_title
            emit(
                f"[墨页推送] 打包完成：包含 {pack_stats['fileCount']} 个文件"
                f"（入口：{resolved_entry}），"
                f"压缩后 {format_size(pack_stats['zipBytes'])}"
            )
        elif src.is_dir():
            if resolved_entry:
                entry_html = (src / resolved_entry).resolve()
                if not entry_html.is_file():
                    raise PushError(f"目录中找不到指定的入口 HTML：{resolved_entry}")
            else:
                entry_html = find_entry_html_in_dir(src)
                if entry_html is not None:
                    resolved_entry = entry_html.relative_to(src).as_posix()
            inferred_title = title or (extract_html_title(entry_html) if entry_html else None) or src.name
            emit(f"[墨页推送] 检测到本地目录，正在打包为干净 ZIP：{src}")
            upload_path, pack_stats = pack_directory_to_zip(src, entry_rel=resolved_entry)
            tmp_dir_to_cleanup = upload_path.parent
            upload_filename = f"{src.name}.zip"
            resolved_title = inferred_title
            source_kind = "directory"
            if not pack_stats["hasHtml"]:
                emit("[墨页推送] 提示：目录中未检测到 .html 文件，将作为普通压缩包推送。")
            emit(
                f"[墨页推送] 打包完成：包含 {pack_stats['fileCount']} 个文件"
                f"（已过滤 {pack_stats['skippedCount']} 项垃圾/缓存文件），"
                f"压缩后 {format_size(pack_stats['zipBytes'])}"
            )
        else:
            ext = src.suffix.lower()
            if ext not in SUPPORTED_SINGLE_EXTS:
                raise PushError(
                    f"不支持的文件类型：{src.name}（仅支持 .html / .htm / .pdf / .zip 或课件目录）",
                    hints=["如果是完整课件项目，请直接传入包含 HTML 和静态资源的文件夹路径。"],
                )
            upload_path = src
            upload_filename = src.name
            if ext == ".zip":
                pack_stats = inspect_zip_file(src)
                resolved_title = title or src.stem
                source_kind = "zip"
            elif ext in {".html", ".htm"}:
                resolved_title = title or extract_html_title(src) or src.stem
                resolved_entry = resolved_entry or src.name
                source_kind = "html"
            else:
                resolved_title = title or src.stem
                source_kind = "pdf"

        file_bytes = upload_path.read_bytes()
        if not file_bytes:
            raise PushError(f"文件内容为空，取消推送：{upload_path}")

        guessed_mime, _ = mimetypes.guess_type(upload_filename)
        if not guessed_mime:
            ext_u = Path(upload_filename).suffix.lower()
            guessed_mime = {
                ".html": "text/html; charset=utf-8",
                ".htm": "text/html; charset=utf-8",
                ".pdf": "application/pdf",
                ".zip": "application/zip",
            }.get(ext_u, "application/octet-stream")

        push_url = f"{base}/api/push"
        emit(
            f"[墨页推送] 正在发送至 {push_url}\n"
            f"           文件：{upload_filename}（{format_size(len(file_bytes))}）\n"
            f"           标题：{resolved_title}"
            + (f"  |  入口：{resolved_entry}" if resolved_entry else "")
            + (f"  |  主题：{subject}" if subject else "")
        )

        headers: dict[str, str] = {
            "User-Agent": "InkBridge-PushCLI/1.0",
            "Accept": "application/json",
            "X-InkBridge-Filename": _ascii_safe_header(upload_filename),
            "X-InkBridge-Title": _ascii_safe_header(resolved_title),
        }
        if subject:
            headers["X-InkBridge-Subject"] = _ascii_safe_header(subject)
        if resolved_entry:
            headers["X-InkBridge-Entry"] = _ascii_safe_header(resolved_entry)

        if mode == "raw":
            payload_bytes = file_bytes
            headers["Content-Type"] = guessed_mime
        else:
            payload_bytes, content_type = _build_multipart_body(
                fields={
                    "title": resolved_title,
                    "subject": subject or "",
                    "filename": upload_filename,
                    "entry": resolved_entry or "",
                },
                file_field="file",
                filename=upload_filename,
                file_bytes=file_bytes,
                content_type=guessed_mime,
            )
            headers["Content-Type"] = content_type

        headers["Content-Length"] = str(len(payload_bytes))

        req = urllib.request.Request(push_url, data=payload_bytes, headers=headers, method="POST")
        t0 = time.monotonic()
        try:
            with _open_without_proxy(req, timeout=timeout) as resp:
                elapsed_ms = round((time.monotonic() - t0) * 1000.0, 1)
                raw_resp = resp.read().decode("utf-8", errors="replace")
                status_code = resp.status
        except urllib.error.HTTPError as exc:
            err_text = exc.read().decode("utf-8", errors="replace")[:500]
            hints = [f"服务端返回详情：{err_text}"] if err_text else []
            if exc.code == 413:
                hints.append("文件体积过大，请移除课件目录中未被引用的大型视频或缓存文件后重试。")
            elif exc.code == 404:
                hints.append("目标服务端未暴露 /api/push 接口，请确认地址与端口正确。")
            elif exc.code >= 500:
                hints.append("目标服务内部处理失败，请查看 iPad App 或 Studio 终端日志。")
            raise PushError(
                f"推送被目标服务拒绝（HTTP {exc.code}）",
                hints=hints,
                status_code=exc.code,
            ) from exc
        except Exception as exc:
            raise _diagnose_url_error(base, exc) from exc

        try:
            server_json = json.loads(raw_resp) if raw_resp.strip() else {}
        except json.JSONDecodeError:
            server_json = {"raw": raw_resp[:500]}

        emit(f"[墨页推送] 推送成功（HTTP {status_code}，耗时 {elapsed_ms} ms）。")
        return {
            "ok": True,
            "target": base,
            "endpoint": push_url,
            "statusCode": status_code,
            "latencyMs": elapsed_ms,
            "source": str(src),
            "sourceKind": source_kind,
            "filename": upload_filename,
            "title": resolved_title,
            "entry": resolved_entry or "",
            "subject": subject or "",
            "bytesSent": len(file_bytes),
            "packStats": pack_stats,
            "response": server_json,
        }
    finally:
        if tmp_dir_to_cleanup and tmp_dir_to_cleanup.exists():
            for child in tmp_dir_to_cleanup.glob("*"):
                try:
                    child.unlink(missing_ok=True)
                except OSError:
                    pass
            try:
                tmp_dir_to_cleanup.rmdir()
            except OSError:
                pass


def build_arg_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(
        prog="push_to_ipad.py",
        description="墨页（InkBridge）局域网课件推送工具 —— 支持单文件 (.html/.pdf/.zip) 与完整 HTML 课件目录一键推送至 iPad 或 Mac 浏览器版。",
        formatter_class=argparse.RawDescriptionHelpFormatter,
        epilog=(
            "使用示例：\n"
            "  1. 探测 iPad 接收服务连通性：\n"
            "     python3 tools/push_to_ipad.py --target http://192.168.1.25:8421 --check\n\n"
            "  2. 推送整个交互式数学课件目录（自动打包 ZIP 并过滤垃圾文件）：\n"
            "     python3 tools/push_to_ipad.py /path/to/interactive-math-q18-q19 \\\n"
            "       --target http://192.168.1.25:8421 --title \"函数与集合压轴精讲\" --subject \"高一数学\"\n\n"
            "  3. 推送单页 HTML 到 Mac 本机浏览器版 Studio：\n"
            "     python3 tools/push_to_ipad.py /path/to/lesson.html --target http://127.0.0.1:8765\n"
        ),
    )
    parser.add_argument(
        "source",
        nargs="?",
        help="要推送的 .html / .pdf / .zip 文件路径，或本地 HTML 课件目录路径（使用 --check 时可省略）",
    )
    parser.add_argument(
        "--target",
        "-t",
        default=os.environ.get("INKBRIDGE_TARGET", "http://127.0.0.1:8765"),
        help="目标接收服务地址（如 http://192.168.1.25:8421 或 http://127.0.0.1:8765，默认读取 INKBRIDGE_TARGET 或本机 8765）",
    )
    parser.add_argument("--title", help="自定义课件笔记标题（默认自动提取 HTML <title> 或文件名）")
    parser.add_argument("--subject", default="", help="目标书架主题分类（例如：高一数学、七年级几何）")
    parser.add_argument("--check", action="store_true", help="仅探测目标服务的 /api/info 连通性与状态")
    parser.add_argument(
        "--bundle-dir",
        action="store_true",
        help="当 source 为单个 .html 文件时，解析并打包该 HTML 与其真实引用的本地静态资源为 ZIP 推送（不含同目录无关文件）",
    )
    parser.add_argument(
        "--include-all-dir-files",
        action="store_true",
        help="配合 --bundle-dir 显式打包父目录下的全部过滤后文件（同时通过 manifest 保留指定 HTML 入口）",
    )
    parser.add_argument(
        "--entry",
        default="",
        help="显式指定 ZIP / 目录课件的入口 HTML 相对路径（如 lesson.html）",
    )
    parser.add_argument(
        "--mode",
        choices=("multipart", "raw"),
        default="multipart",
        help="上传编码模式：multipart（默认，标准表单+Header）或 raw（原始二进制+Header）",
    )
    parser.add_argument("--timeout", type=float, default=30.0, help="网络超时时间（秒，默认 30）")
    parser.add_argument("--json", action="store_true", help="以 JSON 格式输出结果（便于自动化脚本解析）")
    return parser


def main(argv: list[str] | None = None) -> int:
    parser = build_arg_parser()
    args = parser.parse_args(argv)

    def log(msg: str) -> None:
        if not args.json:
            print(msg, flush=True)

    try:
        if args.check:
            log(f"[墨页推送] 正在探测目标服务：{args.target} ...")
            result = check_target(args.target, timeout=args.timeout)
            if args.json:
                print(json.dumps(result, ensure_ascii=False, indent=2))
            else:
                info = result.get("info", {})
                name = info.get("deviceName") or info.get("name") or "未知设备"
                ver = info.get("serviceVersion") or info.get("version") or "未知版本"
                subjects = info.get("subjects") or []
                print(
                    f"[墨页推送] 连通性正常！延迟 {result['latencyMs']} ms\n"
                    f"           服务地址：{result['target']}\n"
                    f"           设备名称：{name}（版本：{ver}）"
                )
                if subjects:
                    if isinstance(subjects, list) and subjects and isinstance(subjects[0], dict):
                        names = [str(s.get("name") or s.get("title") or s) for s in subjects]
                    else:
                        names = [str(s) for s in subjects]
                    print(f"           现有主题：{', '.join(names)}")
            if not args.source:
                return 0

        if not args.source:
            parser.print_help()
            print("\n错误：请提供要推送的文件/目录路径，或使用 --check 探测连通性。", file=sys.stderr)
            return 2

        result = push_path(
            args.source,
            args.target,
            title=args.title,
            subject=args.subject,
            timeout=args.timeout,
            mode=args.mode,
            bundle_dir=args.bundle_dir,
            include_all_dir_files=args.include_all_dir_files,
            entry=args.entry or None,
            log_fn=log,
        )
        if args.json:
            print(json.dumps(result, ensure_ascii=False, indent=2))
        else:
            resp = result.get("response", {})
            if isinstance(resp, dict) and resp:
                summary_keys = [k for k in ("id", "noteId", "title", "url", "message") if k in resp]
                if summary_keys:
                    summary = " | ".join(f"{k}={resp[k]}" for k in summary_keys)
                    print(f"[墨页推送] 服务端回执：{summary}")
        return 0
    except PushError as exc:
        if args.json:
            print(json.dumps(exc.to_dict(), ensure_ascii=False, indent=2))
        else:
            print(f"\n[墨页推送] 失败：{exc.message}", file=sys.stderr)
            if exc.hints:
                print("排查建议：", file=sys.stderr)
                for idx, hint in enumerate(exc.hints, 1):
                    print(f"  {idx}. {hint}", file=sys.stderr)
        return 1
    except KeyboardInterrupt:
        print("\n[墨页推送] 已取消操作。", file=sys.stderr)
        return 130


if __name__ == "__main__":
    raise SystemExit(main())
