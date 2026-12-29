#!/usr/bin/env python3
"""
墨页（InkBridge）工具链端到端自动化自测脚本（零第三方依赖，Python 3 unittest）。

覆盖范围：
  1. push_to_ipad.py：目录清理打包 ZIP、--check 连通性探测、单文件(.html/.pdf/.zip)与目录推送、UTF-8 中文标题与文件名、异常诊断
  2. start_browser_studio.py：/api/info、/api/courses 置顶扫描、/course-file 同源代理与桥脚本注入、路径穿越防御、
     /api/courses/open-path、/api/courses/upload & /api/push、Zip-Slip 拦截、/api/ai-proxy CORS 与转发、
     /api/push-to-ipad 联动推送、/api/storage/* 原子持久化与重启恢复
  3. deploy_to_ipad.sh：bash 语法检查、--help 与 --check-device 行为验证
"""

from __future__ import annotations

import concurrent.futures
import io
import json
import subprocess
import sys
import tempfile
import threading
import unittest
import urllib.error
import urllib.parse
import urllib.request
import zipfile
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from typing import Any

TOOLS_DIR = Path(__file__).resolve().parent
PROJECT_ROOT = TOOLS_DIR.parent
if str(TOOLS_DIR) not in sys.path:
    sys.path.insert(0, str(TOOLS_DIR))
sys.dont_write_bytecode = True

import push_to_ipad  # noqa: E402
import start_browser_studio  # noqa: E402


def http_request(
    url: str,
    *,
    method: str = "GET",
    data: bytes | None = None,
    headers: dict[str, str] | None = None,
) -> tuple[int, dict[str, str], bytes]:
    req = urllib.request.Request(url, data=data, headers=headers or {}, method=method)
    opener = urllib.request.build_opener(urllib.request.ProxyHandler({}))
    try:
        with opener.open(req, timeout=15) as resp:
            return resp.status, dict(resp.headers.items()), resp.read()
    except urllib.error.HTTPError as exc:
        return exc.code, dict(exc.headers.items()), exc.read()


class _MockIPadServer:
    """模拟 iPad 端 FlyingFox LANReceiverServer（/api/info 与 /api/push）。"""

    def __init__(self) -> None:
        self.received: list[dict[str, Any]] = []
        parent = self

        class Handler(BaseHTTPRequestHandler):
            def log_message(self, fmt: str, *args: Any) -> None:
                return

            def do_GET(self) -> None:
                if self.path == "/api/info":
                    body = json.dumps({
                        "appName": "墨页",
                        "deviceName": "Test-iPad",
                        "serviceVersion": "1.0.0",
                        "port": self.server.server_address[1],
                        "subjects": ["高一数学", "七年级几何", "未分类"],
                    }, ensure_ascii=False).encode("utf-8")
                    self.send_response(200)
                    self.send_header("Content-Type", "application/json; charset=utf-8")
                    self.send_header("Content-Length", str(len(body)))
                    self.end_headers()
                    self.wfile.write(body)
                else:
                    self.send_response(404)
                    self.end_headers()

            def do_POST(self) -> None:
                if self.path != "/api/push":
                    self.send_response(404)
                    self.end_headers()
                    return
                length = int(self.headers.get("Content-Length", "0"))
                raw = self.rfile.read(length)
                ct = self.headers.get("Content-Type", "")
                fields, files = ({}, {})
                if ct.lower().startswith("multipart/form-data"):
                    fields, files = start_browser_studio.parse_multipart_form(raw, ct)
                parent.received.append({
                    "content_type": ct,
                    "headers": {k.lower(): v for k, v in self.headers.items()},
                    "fields": fields,
                    "files": {k: {"filename": v["filename"], "size": len(v["data"]), "data": v["data"]} for k, v in files.items()},
                    "raw_len": len(raw),
                })
                resp_body = json.dumps({
                    "ok": True,
                    "id": "mock-note-001",
                    "title": fields.get("title") or urllib.parse.unquote(self.headers.get("X-InkBridge-Title", "")),
                    "subject": fields.get("subject") or urllib.parse.unquote(self.headers.get("X-InkBridge-Subject", "")),
                }, ensure_ascii=False).encode("utf-8")
                self.send_response(201)
                self.send_header("Content-Type", "application/json; charset=utf-8")
                self.send_header("Content-Length", str(len(resp_body)))
                self.end_headers()
                self.wfile.write(resp_body)

        self.server = ThreadingHTTPServer(("127.0.0.1", 0), Handler)
        self.thread = threading.Thread(target=self.server.serve_forever, daemon=True)

    @property
    def base_url(self) -> str:
        return f"http://127.0.0.1:{self.server.server_address[1]}"

    def __enter__(self) -> "_MockIPadServer":
        self.thread.start()
        return self

    def __exit__(self, *args: Any) -> None:
        self.server.shutdown()
        self.server.server_close()


class _MockAIServer:
    """模拟上游 AI Vision API 端点（验证 /api/ai-proxy 透传请求头、请求体与响应）。"""

    def __init__(self) -> None:
        self.last_request: dict[str, Any] = {}
        parent = self

        class Handler(BaseHTTPRequestHandler):
            def log_message(self, fmt: str, *args: Any) -> None:
                return

            def do_POST(self) -> None:
                length = int(self.headers.get("Content-Length", "0"))
                raw = self.rfile.read(length)
                parent.last_request = {
                    "path": self.path,
                    "auth": self.headers.get("Authorization"),
                    "body": json.loads(raw.decode("utf-8")),
                }
                if self.path == "/v1/error":
                    err = json.dumps({"error": {"message": "invalid api key"}}).encode("utf-8")
                    self.send_response(401)
                    self.send_header("Content-Type", "application/json")
                    self.send_header("Content-Length", str(len(err)))
                    self.end_headers()
                    self.wfile.write(err)
                    return

                out = json.dumps({
                    "choices": [{"message": {"content": '{"intent":"solve","finalAnswerLatex":"x = 2"}'}}],
                    "echoModel": parent.last_request["body"].get("model"),
                }, ensure_ascii=False).encode("utf-8")
                self.send_response(200)
                self.send_header("Content-Type", "application/json; charset=utf-8")
                self.send_header("Content-Length", str(len(out)))
                self.end_headers()
                self.wfile.write(out)

        self.server = ThreadingHTTPServer(("127.0.0.1", 0), Handler)
        self.thread = threading.Thread(target=self.server.serve_forever, daemon=True)

    @property
    def base_url(self) -> str:
        return f"http://127.0.0.1:{self.server.server_address[1]}"

    def __enter__(self) -> "_MockAIServer":
        self.thread.start()
        return self

    def __exit__(self, *args: Any) -> None:
        self.server.shutdown()
        self.server.server_close()


class TestPushToIPad(unittest.TestCase):
    def test_pack_directory_filters_junk_files(self) -> None:
        with tempfile.TemporaryDirectory(prefix="ink_pack_test_") as tmp:
            course_dir = Path(tmp) / "math_lesson"
            (course_dir / "assets").mkdir(parents=True)
            (course_dir / ".git").mkdir()
            (course_dir / "__MACOSX").mkdir()
            (course_dir / "node_modules" / "pkg").mkdir(parents=True)
            (course_dir / "index.html").write_text("<html><title>二次函数</title><body>OK</body></html>", encoding="utf-8")
            (course_dir / "assets" / "fig.svg").write_text("<svg></svg>", encoding="utf-8")
            (course_dir / ".DS_Store").write_bytes(b"junk")
            (course_dir / "._index.html").write_bytes(b"junk")
            (course_dir / ".git" / "HEAD").write_text("ref: refs/heads/main", encoding="utf-8")
            (course_dir / "__MACOSX" / "trash").write_bytes(b"junk")
            (course_dir / "node_modules" / "pkg" / "index.js").write_text("x", encoding="utf-8")

            zip_path, stats = push_to_ipad.pack_directory_to_zip(course_dir)
            try:
                self.assertEqual(stats["fileCount"], 2)
                self.assertGreaterEqual(stats["skippedCount"], 4)
                self.assertTrue(stats["hasHtml"])
                with zipfile.ZipFile(zip_path, "r") as zf:
                    names = sorted(zf.namelist())
                    self.assertEqual(names, ["assets/fig.svg", "index.html"])
            finally:
                zip_path.unlink(missing_ok=True)
                zip_path.parent.rmdir()

    def test_check_and_push_all_supported_types(self) -> None:
        with _MockIPadServer() as ipad, tempfile.TemporaryDirectory(prefix="ink_push_test_") as tmp:
            tmp_path = Path(tmp)

            # 1. --check
            info = push_to_ipad.check_target(ipad.base_url)
            self.assertTrue(info["ok"])
            self.assertEqual(info["info"]["deviceName"], "Test-iPad")

            # 2. 推送中文名 .html
            html_file = tmp_path / "相交线与平行线_测试.html"
            html_file.write_text("<!doctype html><html><head><title>相交线测试课件</title></head><body><h1>正文</h1></body></html>", encoding="utf-8")
            res_html = push_to_ipad.push_path(html_file, ipad.base_url, subject="七年级几何")
            self.assertTrue(res_html["ok"])
            self.assertEqual(res_html["statusCode"], 201)
            self.assertEqual(res_html["title"], "相交线测试课件")
            last = ipad.received[-1]
            self.assertEqual(last["files"]["file"]["filename"], "相交线与平行线_测试.html")
            self.assertEqual(last["fields"]["subject"], "七年级几何")

            # 3. 推送 .pdf
            pdf_file = tmp_path / "函数讲义.pdf"
            pdf_file.write_bytes(b"%PDF-1.4\n%mock\n")
            res_pdf = push_to_ipad.push_path(pdf_file, ipad.base_url, title="函数讲义PDF", mode="raw")
            self.assertTrue(res_pdf["ok"])
            self.assertEqual(res_pdf["sourceKind"], "pdf")
            self.assertEqual(
                urllib.parse.unquote(ipad.received[-1]["headers"]["x-inkbridge-title"]),
                "函数讲义PDF",
            )

            # 4. 推送本地课件目录（自动打包 ZIP）
            dir_course = tmp_path / "demo_dir_course"
            dir_course.mkdir()
            (dir_course / "index.html").write_text("<html><title>目录课件</title><body>hi</body></html>", encoding="utf-8")
            (dir_course / ".DS_Store").write_bytes(b"junk")
            res_dir = push_to_ipad.push_path(dir_course, ipad.base_url, subject="高一数学")
            self.assertTrue(res_dir["ok"])
            self.assertEqual(res_dir["sourceKind"], "directory")
            self.assertTrue(res_dir["filename"].endswith(".zip"))
            self.assertEqual(res_dir["packStats"]["fileCount"], 1)

            # 5. CLI --check --json 模式自测
            proc = subprocess.run(
                [sys.executable, str(TOOLS_DIR / "push_to_ipad.py"), "--target", ipad.base_url, "--check", "--json"],
                capture_output=True,
                text=True,
                check=False,
            )
            self.assertEqual(proc.returncode, 0, proc.stderr)
            parsed = json.loads(proc.stdout)
            self.assertTrue(parsed["ok"])

            # 6. 无法连接的目标应返回结构化中文排查建议
            with self.assertRaises(push_to_ipad.PushError) as ctx_err:
                push_to_ipad.check_target("http://127.0.0.1:1", timeout=2.0)
            self.assertTrue(len(ctx_err.exception.hints) >= 1)


class TestStudioIntegrity(unittest.TestCase):
    """合成数据、隔离书架和本机模拟接收器，不访问真实课件目录或 iPad。"""

    def setUp(self) -> None:
        tmp = tempfile.TemporaryDirectory(prefix="ink_studio_integrity_")
        self.addCleanup(tmp.cleanup)
        root = Path(tmp.name)
        (root / "scratch").mkdir()
        self.server = start_browser_studio.create_studio_server(
            host="127.0.0.1", port=0, project_root=PROJECT_ROOT, scratch_root=root / "scratch",
            data_dir=root / "studio", quiet=True,
        )
        self.url = f"http://127.0.0.1:{self.server.server_address[1]}"
        threading.Thread(target=self.server.serve_forever, daemon=True).start()
        self.addCleanup(self.server.server_close)
        self.addCleanup(self.server.shutdown)

    def test_incomplete_writes_preserve_note_and_library(self) -> None:
        ctx = self.server.ctx
        for key in ("note_draw", "library"):
            ctx.put_storage(key, b'{"_rev":1,"strokes":["A","B"]}')
            original = ctx.get_storage(key)[1]
            for method in ("PUT", "POST"):
                for data in (b'{"_rev":2,', b'{"_rev":2,"x":"\xff"}', b'', b'null', b'[]', b'{"x":NaN}'):
                    code, _, _ = http_request(
                        f"{self.url}/api/storage/{key}", method=method, data=data,
                        headers={"Content-Type": "application/json"},
                    )
                    self.assertEqual(code, 400, (key, method, data))
                    self.assertEqual(ctx.get_storage(key)[1], original)
            # 中途断开的请求有时只差结尾几个字节，剩余前缀甚至仍然是合法 JSON。
            handler = object.__new__(start_browser_studio.StudioRequestHandler)
            handler.server = self.server
            for length in ("70", "-4", "invalid"):
                handler.rfile = io.BytesIO(b'{"_rev":2}')
                handler.headers = {"Content-Length": length}
                with self.assertRaises(ValueError):
                    handler._write_storage(key)
                self.assertEqual(ctx.get_storage(key)[1], original)
        ctx.put_storage("plain", b"hello")
        self.assertEqual(json.loads(ctx.get_storage("plain")[1]), {"raw": "hello"})

    def test_nested_zip_preserves_entry_and_sibling_dependencies(self) -> None:
        source = io.BytesIO()
        entry = "pages/lesson.html"
        with zipfile.ZipFile(source, "w") as zip_out:
            zip_out.writestr("inkbridge-manifest.json", json.dumps({"entryRelativePath": entry}))
            zip_out.writestr(entry, '<html><script src="../assets/app.js"></script></html>')
            zip_out.writestr("assets/app.js", "window.present = true;")
            zip_out.writestr("unrelated.txt", "full directory only")
        ctx = self.server.ctx
        course = ctx.import_uploaded_bytes(filename="lesson.zip", data=source.getvalue())
        self.assertEqual(course["entryRel"], entry)
        self.assertIsNone(ctx.registered_bundle_root(Path(course["absPath"]), "unrelated"))
        with _MockIPadServer() as receiver:
            for include_all in (False, True):
                payload = {
                    "target": receiver.base_url, "coursePath": course["absPath"], "bundleDir": True,
                    "includeAllDirFiles": include_all, "entry": "lesson.html",
                }
                if include_all:
                    payload.update(courseId=course["id"], entry=entry)
                code, _, reply = http_request(
                    f"{self.url}/api/push-to-ipad", method="POST", data=json.dumps(payload).encode(),
                    headers={"Content-Type": "application/json"},
                )
                self.assertEqual(code, 200, reply)
                sent = receiver.received[-1]
                self.assertEqual(sent["fields"]["entry"], entry)
                self.assertEqual(sent["headers"]["x-inkbridge-entry"], entry)
                with zipfile.ZipFile(io.BytesIO(sent["files"]["file"]["data"])) as zf:
                    self.assertIn(entry, zf.namelist())
                    self.assertEqual(zf.read("assets/app.js"), b"window.present = true;")
                    self.assertEqual("unrelated.txt" in zf.namelist(), include_all)
                    self.assertEqual(json.loads(zf.read("inkbridge-manifest.json"))["entryRelativePath"], entry)


class TestBrowserStudioServer(unittest.TestCase):
    def setUp(self) -> None:
        self._tmp = tempfile.TemporaryDirectory(prefix="ink_studio_test_")
        self.data_dir = Path(self._tmp.name) / ".studio-data"
        # 可移植性：本机存在真实教学课件时优先实测真实目录；无固定本机路径时自动生成自包含临时课件
        real_q18 = start_browser_studio.DEFAULT_SCRATCH_ROOT / "interactive-math-q18-q19" / "index.html"
        real_par = (
            start_browser_studio.DEFAULT_SCRATCH_ROOT
            / "grade7_ch1_parallel_lines"
            / "相交线与平行线_90分钟教材同步教学课件.html"
        )
        if real_q18.is_file() and real_par.is_file():
            self.scratch_root = start_browser_studio.DEFAULT_SCRATCH_ROOT
            self.using_real_scratch = True
        else:
            self.scratch_root = Path(self._tmp.name) / "portable_scratch"
            (self.scratch_root / "interactive-math-q18-q19").mkdir(parents=True)
            (self.scratch_root / "grade7_ch1_parallel_lines").mkdir(parents=True)
            (self.scratch_root / "interactive-math-q18-q19" / "index.html").write_text(
                "<!doctype html><html><head><title>第18题与第19题测试课件</title></head>"
                "<body><h1>便携测试课件 Q18/Q19</h1><p>" + ("数学推导内容 " * 30) + "</p></body></html>",
                encoding="utf-8",
            )
            (
                self.scratch_root
                / "grade7_ch1_parallel_lines"
                / "相交线与平行线_90分钟教材同步教学课件.html"
            ).write_text(
                "<!doctype html><html><head><title>相交线与平行线测试课件</title></head>"
                "<body><h1>便携测试课件 平行线</h1><p>" + ("几何推导内容 " * 30) + "</p></body></html>",
                encoding="utf-8",
            )
            self.using_real_scratch = False

        self.server = start_browser_studio.create_studio_server(
            host="127.0.0.1",
            port=0,
            project_root=PROJECT_ROOT,
            scratch_root=self.scratch_root,
            data_dir=self.data_dir,
            quiet=True,
        )
        self.base_url = f"http://127.0.0.1:{self.server.server_address[1]}"
        self.thread = threading.Thread(target=self.server.serve_forever, daemon=True)
        self.thread.start()

    def tearDown(self) -> None:
        self.server.shutdown()
        self.server.server_close()
        self._tmp.cleanup()

    def test_info_and_courses_scan_priority(self) -> None:
        code, _, body = http_request(f"{self.base_url}/api/info")
        self.assertEqual(code, 200)
        info = json.loads(body.decode("utf-8"))
        self.assertTrue(info["ok"])
        self.assertTrue(info["vendorReady"]["katex"])
        self.assertTrue(info["vendorReady"]["functionPlot"])

        code, _, body = http_request(f"{self.base_url}/api/courses")
        self.assertEqual(code, 200)
        data = json.loads(body.decode("utf-8"))
        self.assertTrue(data["ok"])
        rel_paths = [c["relPath"] for c in data["courses"]]
        self.assertGreaterEqual(len(rel_paths), 2)
        self.assertEqual(rel_paths[0], "interactive-math-q18-q19/index.html")
        self.assertEqual(rel_paths[1], "grade7_ch1_parallel_lines/相交线与平行线_90分钟教材同步教学课件.html")

    def test_course_file_proxy_injection_and_security(self) -> None:
        # 1. 访问 ASCII 课件并验证自动注入 InkHTMLBridge.js
        code, headers, body = http_request(f"{self.base_url}/course-file/interactive-math-q18-q19/index.html")
        self.assertEqual(code, 200)
        text = body.decode("utf-8")
        self.assertIn('data-inkbridge-injected="1"', text)
        self.assertIn("/bridge/InkHTMLBridge.js", text)
        self.assertNotIn("X-Frame-Options", headers)

        # 2. 访问中文名课件及 ?raw=1
        cn_rel = urllib.parse.quote("grade7_ch1_parallel_lines/相交线与平行线_90分钟教材同步教学课件.html", safe="/")
        code, _, body_raw = http_request(f"{self.base_url}/course-file/{cn_rel}?raw=1")
        self.assertEqual(code, 200)
        self.assertNotIn('data-inkbridge-injected="1"', body_raw.decode("utf-8"))

        # 3. 验证 /bridge/InkHTMLBridge.js 可加载
        code, hdrs, js_body = http_request(f"{self.base_url}/bridge/InkHTMLBridge.js")
        self.assertEqual(code, 200)
        self.assertIn("InkHTMLBridge", js_body.decode("utf-8"))
        self.assertTrue(hdrs.get("X-InkBridge-Script-Source"))

        # 4. 验证路径穿越攻击被 403 拒绝
        code, _, _ = http_request(f"{self.base_url}/course-file/%2e%2e/%2e%2e/etc/passwd")
        self.assertEqual(code, 403)

    def test_open_local_path_and_upload_and_zip_slip_protection(self) -> None:
        ext_dir = Path(self._tmp.name) / "external_course"
        ext_dir.mkdir()
        (ext_dir / "lesson.html").write_text("<html><title>外部本地课件</title><body><img src='pic.svg'></body></html>", encoding="utf-8")
        (ext_dir / "pic.svg").write_text("<svg width='10' height='10'></svg>", encoding="utf-8")

        # 1. 打开任意本机路径
        req_body = json.dumps({"path": str(ext_dir / "lesson.html"), "subject": "自测"}).encode("utf-8")
        code, _, resp = http_request(f"{self.base_url}/api/courses/open-path", method="POST", data=req_body, headers={"Content-Type": "application/json"})
        self.assertEqual(code, 200)
        opened = json.loads(resp.decode("utf-8"))
        self.assertTrue(opened["ok"])
        course_url = opened["url"]

        # 2. 同源读取 HTML 与同目录静态图片
        code, _, html_bytes = http_request(f"{self.base_url}{course_url}")
        self.assertEqual(code, 200)
        self.assertIn("外部本地课件", html_bytes.decode("utf-8"))
        sibling_url = course_url.rsplit("/", 1)[0] + "/pic.svg"
        code, _, svg_bytes = http_request(f"{self.base_url}{sibling_url}")
        self.assertEqual(code, 200)
        self.assertIn("<svg", svg_bytes.decode("utf-8"))

        # 3. 通过 push_to_ipad.py 直接推送到本机浏览器 Studio (/api/push)
        pushed = push_to_ipad.push_path(ext_dir, self.base_url, title="局域网推入Studio", subject="数学")
        self.assertTrue(pushed["ok"])
        self.assertIn("/course-file/@studio/", pushed["response"]["url"])

        # 4. 验证恶意 Zip-Slip 压缩包被严格拦截
        evil_zip = Path(self._tmp.name) / "evil.zip"
        with zipfile.ZipFile(evil_zip, "w") as zf:
            zf.writestr("../escape.txt", "pwned")
            zf.writestr("index.html", "<html><body>ok</body></html>")
        code, _, err_body = http_request(
            f"{self.base_url}/api/courses/upload",
            method="POST",
            data=evil_zip.read_bytes(),
            headers={"Content-Type": "application/zip", "X-InkBridge-Filename": "evil.zip"},
        )
        self.assertEqual(code, 400)
        self.assertIn("穿越", err_body.decode("utf-8"))

    def test_ai_proxy_and_push_to_ipad_route(self) -> None:
        with _MockAIServer() as ai_srv, _MockIPadServer() as ipad_srv:
            # 1. AI Proxy 正常转发 + CORS 响应头
            proxy_payload = json.dumps({
                "targetUrl": f"{ai_srv.base_url}/v1/chat/completions",
                "headers": {"Authorization": "Bearer test-secret-key"},
                "body": {"model": "vision-pro", "messages": [{"role": "user", "content": "1+1"}]},
            }).encode("utf-8")
            code, hdrs, body = http_request(
                f"{self.base_url}/api/ai-proxy",
                method="POST",
                data=proxy_payload,
                headers={"Content-Type": "application/json"},
            )
            self.assertEqual(code, 200)
            self.assertEqual(hdrs.get("Access-Control-Allow-Origin"), "*")
            self.assertEqual(ai_srv.last_request["auth"], "Bearer test-secret-key")
            self.assertEqual(json.loads(body.decode("utf-8"))["echoModel"], "vision-pro")

            # 2. AI Proxy 透传上游 401 状态
            err_payload = json.dumps({"targetUrl": f"{ai_srv.base_url}/v1/error", "body": {}}).encode("utf-8")
            code, _, _ = http_request(f"{self.base_url}/api/ai-proxy", method="POST", data=err_payload, headers={"Content-Type": "application/json"})
            self.assertEqual(code, 401)

            # 3. AI Proxy 拒绝非法 file:// 协议
            bad_scheme = json.dumps({"targetUrl": "file:///etc/passwd"}).encode("utf-8")
            code, _, _ = http_request(f"{self.base_url}/api/ai-proxy", method="POST", data=bad_scheme, headers={"Content-Type": "application/json"})
            self.assertEqual(code, 400)

            # 4. Studio 一键推送到 iPad（/api/push-to-ipad）
            push_req = json.dumps({
                "target": ipad_srv.base_url,
                "coursePath": "/course-file/interactive-math-q18-q19/index.html",
                "title": "浏览器一键推送课件",
                "subject": "压轴题",
            }).encode("utf-8")
            code, _, body = http_request(f"{self.base_url}/api/push-to-ipad", method="POST", data=push_req, headers={"Content-Type": "application/json"})
            self.assertEqual(code, 200)
            res = json.loads(body.decode("utf-8"))
            self.assertTrue(res["ok"])
            self.assertEqual(len(ipad_srv.received), 1)
            self.assertEqual(ipad_srv.received[0]["fields"]["title"], "浏览器一键推送课件")

    def test_storage_persistence_and_isolation(self) -> None:
        # 1. 写入嵌套路径笔迹与笔记列表
        notebooks = [{"id": "nb-1", "title": "高一函数笔记", "subject": "数学"}]
        code, _, body = http_request(
            f"{self.base_url}/api/storage/notebooks",
            method="POST",
            data=json.dumps(notebooks, ensure_ascii=False).encode("utf-8"),
            headers={"Content-Type": "application/json"},
        )
        self.assertEqual(code, 200)
        self.assertTrue(json.loads(body.decode("utf-8"))["ok"])

        ink_data = {"sceneKey": "nav:第-18-题", "strokes": [{"pts": [[10, 20, 0.5], [30, 40, 0.8]]}]}
        code, _, _ = http_request(
            f"{self.base_url}/api/storage/ink/nb-1/scene_18",
            method="POST",
            data=json.dumps(ink_data, ensure_ascii=False).encode("utf-8"),
            headers={"Content-Type": "application/json"},
        )
        self.assertEqual(code, 200)

        # 2. 读回校验一致
        code, _, body = http_request(f"{self.base_url}/api/storage/notebooks")
        self.assertEqual(code, 200)
        self.assertEqual(json.loads(body.decode("utf-8"))[0]["title"], "高一函数笔记")

        code, _, body = http_request(f"{self.base_url}/api/storage/ink/nb-1/scene_18")
        self.assertEqual(code, 200)
        self.assertEqual(json.loads(body.decode("utf-8"))["sceneKey"], "nav:第-18-题")

        # 3. 列表与删除
        code, _, body = http_request(f"{self.base_url}/api/storage")
        self.assertEqual(code, 200)
        keys = [k["key"] for k in json.loads(body.decode("utf-8"))["keys"]]
        self.assertIn("notebooks", keys)
        self.assertIn("ink/nb-1/scene_18", keys)

        code, _, _ = http_request(f"{self.base_url}/api/storage/ink/nb-1/scene_18", method="DELETE")
        self.assertEqual(code, 200)
        code, _, _ = http_request(f"{self.base_url}/api/storage/ink/nb-1/scene_18")
        self.assertEqual(code, 404)

        # 4. 阻止路径穿越键名
        code, _, _ = http_request(f"{self.base_url}/api/storage/%2e%2e/escape", method="POST", data=b"{}")
        self.assertEqual(code, 400)

    def test_p1_06_single_html_bundle_preserves_entry_and_excludes_unrelated(self) -> None:
        # 构造含多入口 HTML、真实依赖链（HTML -> CSS -> SVG）与无关文件 other.txt 的目录
        src = Path(self._tmp.name) / "lessons_p106"
        (src / "css").mkdir(parents=True)
        (src / "img").mkdir(parents=True)
        (src / "index.html").write_text("<html><title>A</title><body>A</body></html>", encoding="utf-8")
        (src / "lesson.html").write_text(
            '<html><head><title>B</title><link rel="stylesheet" href="css/style.css"></head>'
            '<body>B<script src="app.js"></script></body></html>',
            encoding="utf-8",
        )
        (src / "css" / "style.css").write_text("body { background: url(../img/logo.svg); }", encoding="utf-8")
        (src / "img" / "logo.svg").write_text("<svg xmlns='http://www.w3.org/2000/svg'></svg>", encoding="utf-8")
        (src / "app.js").write_text("console.log('lesson B');", encoding="utf-8")
        (src / "other.txt").write_text("unrelated secret file", encoding="utf-8")

        # 1. 默认 bundle_dir=True 仅打包 lesson.html + 真实依赖 + inkbridge-manifest.json
        result = push_to_ipad.push_path(src / "lesson.html", self.base_url, bundle_dir=True)
        self.assertTrue(result["ok"])
        rec = result["response"]["course"]
        self.assertEqual(rec["title"], "B")
        self.assertTrue(rec["url"].endswith("/lesson.html"))
        code, _, raw_html = http_request(f"{self.base_url}{rec['url']}?raw=1")
        self.assertEqual(code, 200)
        self.assertIn("<body>B", raw_html.decode("utf-8"))

        bundle_dir = Path(rec["bundleDir"])
        bundle_files = sorted(p.relative_to(bundle_dir).as_posix() for p in bundle_dir.rglob("*") if p.is_file())
        self.assertIn("lesson.html", bundle_files)
        self.assertIn("css/style.css", bundle_files)
        self.assertIn("img/logo.svg", bundle_files)
        self.assertIn("app.js", bundle_files)
        self.assertIn("inkbridge-manifest.json", bundle_files)
        self.assertNotIn("other.txt", bundle_files)
        self.assertNotIn("index.html", bundle_files)

        # 2. 显式 include_all_dir_files=True 仍通过 manifest 保留指定入口 lesson.html
        result_all = push_to_ipad.push_path(
            src / "lesson.html",
            self.base_url,
            bundle_dir=True,
            include_all_dir_files=True,
        )
        rec_all = result_all["response"]["course"]
        self.assertEqual(rec_all["title"], "B")
        self.assertTrue(rec_all["url"].endswith("/lesson.html"))
        self.assertTrue((Path(rec_all["bundleDir"]) / "other.txt").is_file())

    def test_p1_08_concurrent_upload_preserves_all_manifest_entries(self) -> None:
        ctx = self.server.ctx
        orig_load = ctx._load_manifest
        barrier = threading.Barrier(2)

        def simultaneous_read() -> list[dict[str, Any]]:
            m = orig_load()
            try:
                barrier.wait(timeout=1.5)
            except threading.BrokenBarrierError:
                pass
            return m

        def upload(name: str) -> int:
            return http_request(
                f"{self.base_url}/api/courses/upload",
                method="POST",
                data=f"<html><title>{name}</title><body>{name}</body></html>".encode("utf-8"),
                headers={
                    "X-InkBridge-Filename": f"{name}.html",
                    "X-InkBridge-Title": name,
                },
            )[0]

        # 1. 双线程屏障强压验证临界区互斥，防止丢失清单项
        ctx._load_manifest = simultaneous_read  # type: ignore[method-assign]
        try:
            with concurrent.futures.ThreadPoolExecutor(2) as pool:
                replies = list(pool.map(upload, ["C", "D"]))
        finally:
            ctx._load_manifest = orig_load  # type: ignore[method-assign]

        self.assertEqual(replies, [200, 200])
        files = sorted(p.name for p in ctx.courses_dir.rglob("*.html") if p.stem in {"C", "D"})
        self.assertEqual(files, ["C.html", "D.html"])
        seen = sorted(c["title"] for c in ctx.scan_courses(force_refresh=True) if c["title"] in {"C", "D"})
        self.assertEqual(seen, ["C", "D"])

        # 2. 6 线程高并发突发上传
        names = [f"Batch_{i}" for i in range(6)]
        with concurrent.futures.ThreadPoolExecutor(6) as pool:
            burst_replies = list(pool.map(upload, names))
        self.assertEqual(burst_replies, [200] * 6)
        seen_burst = sorted(c["title"] for c in ctx.scan_courses(force_refresh=True) if c["title"] in names)
        self.assertEqual(seen_burst, sorted(names))

    def test_p2_13_dotted_storage_keys_and_optimistic_rev_conflict(self) -> None:
        # 1. 带点号、双扩展名、冒号与嵌套路径键无损隔离
        pairs = [
            ("scene.1", b"1"),
            ("scene.2", b"2"),
            ("foo.json", b'"literal-json-key"'),
            ("foo", b'"plain-key"'),
            ("ink/nb.1/scene.2", b'{"strokes": 3}'),
            ("ns:chapter.1", b'{"ok": true}'),
        ]
        for k, val in pairs:
            enc = urllib.parse.quote(k, safe="/")
            code, _, _ = http_request(f"{self.base_url}/api/storage/{enc}", method="PUT", data=val)
            self.assertEqual(code, 200, f"写入键 {k} 失败")

        self.assertEqual(json.loads(http_request(f"{self.base_url}/api/storage/scene.1")[2]), 1)
        self.assertEqual(json.loads(http_request(f"{self.base_url}/api/storage/scene.2")[2]), 2)
        self.assertEqual(json.loads(http_request(f"{self.base_url}/api/storage/foo.json")[2]), "literal-json-key")
        self.assertEqual(json.loads(http_request(f"{self.base_url}/api/storage/foo")[2]), "plain-key")
        self.assertEqual(json.loads(http_request(f"{self.base_url}/api/storage/ink/nb.1/scene.2")[2])["strokes"], 3)

        listed_keys = [item["key"] for item in json.loads(http_request(f"{self.base_url}/api/storage")[2])["keys"]]
        for k, _ in pairs:
            self.assertIn(k, listed_keys)

        # 删除 scene.1 绝不影响 scene.2
        code, _, _ = http_request(f"{self.base_url}/api/storage/scene.1", method="DELETE")
        self.assertEqual(code, 200)
        self.assertEqual(http_request(f"{self.base_url}/api/storage/scene.1")[0], 404)
        self.assertEqual(json.loads(http_request(f"{self.base_url}/api/storage/scene.2")[2]), 2)

        # 2. 可选乐观锁 X-InkBridge-Base-Rev：旧版本写入返回 409 Conflict 并携带最新服务端数据
        code, _, _ = http_request(
            f"{self.base_url}/api/storage/note_rev_test",
            method="PUT",
            data=json.dumps({"_rev": 2, "strokes": [1, 2]}).encode("utf-8"),
            headers={"Content-Type": "application/json", "X-InkBridge-Base-Rev": "1"},
        )
        self.assertEqual(code, 200)

        # 模拟未同步的旧标签页基于 rev=1 覆盖 rev=2 -> 必须拦截返回 409
        code, _, conflict_body = http_request(
            f"{self.base_url}/api/storage/note_rev_test",
            method="PUT",
            data=json.dumps({"_rev": 2, "strokes": [1]}).encode("utf-8"),
            headers={"Content-Type": "application/json", "X-InkBridge-Base-Rev": "1"},
        )
        self.assertEqual(code, 409)
        conflict_json = json.loads(conflict_body.decode("utf-8"))
        self.assertTrue(conflict_json["conflict"])
        self.assertEqual(conflict_json["currentRev"], 2)
        self.assertEqual(conflict_json["current"]["strokes"], [1, 2])

        # 携带正确基线 rev=2 升级为 rev=3 -> 成功
        code, _, ok_body = http_request(
            f"{self.base_url}/api/storage/note_rev_test",
            method="PUT",
            data=json.dumps({"_rev": 3, "strokes": [1, 2, 3]}).encode("utf-8"),
            headers={"Content-Type": "application/json", "X-InkBridge-Base-Rev": "2"},
        )
        self.assertEqual(code, 200)
        self.assertEqual(json.loads(ok_body.decode("utf-8")).get("rev"), 3)

    def test_p2_20_multiple_external_entries_in_same_directory(self) -> None:
        ext_dir = Path(self._tmp.name) / "multi_ext"
        ext_dir.mkdir()
        (ext_dir / "index.html").write_text("<html><title>首页</title><body>A</body></html>", encoding="utf-8")
        (ext_dir / "lesson.html").write_text("<html><title>课时一</title><body>B</body></html>", encoding="utf-8")

        for name in ("index.html", "lesson.html", "lesson.html"):
            code, _, _ = http_request(
                f"{self.base_url}/api/courses/open-path",
                method="POST",
                data=json.dumps({"path": str(ext_dir / name)}).encode("utf-8"),
                headers={"Content-Type": "application/json"},
            )
            self.assertEqual(code, 200)

        ext_entries = [
            c["entryRel"]
            for c in self.server.ctx.scan_courses(force_refresh=True)
            if c.get("source") == "external"
        ]
        self.assertEqual(ext_entries, ["index.html", "lesson.html"])

    def test_p2_11_delete_course_uploaded_external_and_scratch_hide_unhide(self) -> None:
        # 1. 删除已上传课件：清理副本目录与 manifest，重扫不再出现
        code, _, up_body = http_request(
            f"{self.base_url}/api/courses/upload",
            method="POST",
            data="<html><title>待删上传课件</title><body>del</body></html>".encode("utf-8"),
            headers={
                "X-InkBridge-Filename": "temp_del.html",
                "X-InkBridge-Title": urllib.parse.quote("待删上传课件", safe=""),
            },
        )
        self.assertEqual(code, 200)
        up_course = json.loads(up_body.decode("utf-8"))["course"]
        up_id = up_course["id"]
        self.assertTrue(Path(up_course["bundleDir"]).is_dir())

        code, _, del_body = http_request(f"{self.base_url}/api/courses/{up_id}", method="DELETE")
        self.assertEqual(code, 200)
        self.assertEqual(json.loads(del_body.decode("utf-8"))["action"], "deleted")
        self.assertFalse(Path(up_course["bundleDir"]).exists())
        self.assertNotIn(up_id, [c["id"] for c in self.server.ctx.scan_courses(force_refresh=True)])

        # 2. 删除外部课件登记：仅注销索引，绝不删磁盘原件
        ext_file = Path(self._tmp.name) / "keep_original.html"
        ext_file.write_text("<html><title>外部保留原件</title><body>keep</body></html>", encoding="utf-8")
        code, _, open_body = http_request(
            f"{self.base_url}/api/courses/open-path",
            method="POST",
            data=json.dumps({"path": str(ext_file)}).encode("utf-8"),
            headers={"Content-Type": "application/json"},
        )
        self.assertEqual(code, 200)
        ext_id = json.loads(open_body.decode("utf-8"))["course"]["id"]

        code, _, del_ext = http_request(
            f"{self.base_url}/api/courses/{urllib.parse.quote(ext_id, safe='')}",
            method="DELETE",
        )
        self.assertEqual(code, 200)
        self.assertEqual(json.loads(del_ext.decode("utf-8"))["action"], "unregistered")
        self.assertTrue(ext_file.is_file())
        self.assertNotIn(ext_id, [c["id"] for c in self.server.ctx.scan_courses(force_refresh=True)])

        # 3. 删除 scratch 扫描课件：持久化隐藏但不删磁盘原件，且支持 unhide 恢复
        scratch_courses = [c for c in self.server.ctx.scan_courses(force_refresh=True) if c["source"] == "scratch"]
        self.assertTrue(len(scratch_courses) >= 1)
        target_sc = scratch_courses[0]
        sc_id = target_sc["id"]
        sc_abs = Path(target_sc["absPath"])

        code, _, del_sc = http_request(
            f"{self.base_url}/api/courses/{urllib.parse.quote(sc_id, safe='')}",
            method="DELETE",
        )
        self.assertEqual(code, 200)
        self.assertEqual(json.loads(del_sc.decode("utf-8"))["action"], "hidden")
        self.assertTrue(sc_abs.is_file())
        self.assertNotIn(sc_id, [c["id"] for c in self.server.ctx.scan_courses(force_refresh=True)])

        code, _, unhide_res = http_request(
            f"{self.base_url}/api/courses/unhide",
            method="POST",
            data=json.dumps({"id": sc_id}).encode("utf-8"),
            headers={"Content-Type": "application/json"},
        )
        self.assertEqual(code, 200)
        self.assertTrue(json.loads(unhide_res.decode("utf-8"))["ok"])
        self.assertIn(sc_id, [c["id"] for c in self.server.ctx.scan_courses(force_refresh=True)])

    def test_r5_nested_zip_manifest_entry_and_invalid_entry_rejection(self) -> None:
        # 1. 带唯一顶层目录 pack/ 的 ZIP，清单在 pack/inkbridge-manifest.json 指向 lesson.html
        nested_zip = Path(self._tmp.name) / "nested_r5.zip"
        with zipfile.ZipFile(nested_zip, "w") as zf:
            zf.writestr("pack/index.html", "<html><title>A</title><body>A</body></html>")
            zf.writestr("pack/lesson.html", "<html><title>B</title><body>B</body></html>")
            zf.writestr("pack/inkbridge-manifest.json", json.dumps({"entryRelativePath": "lesson.html"}))

        res = push_to_ipad.push_path(nested_zip, self.base_url)
        self.assertTrue(res["ok"])
        course = res["response"]["course"]
        self.assertTrue(course["url"].endswith("/pack/lesson.html"), f"实际入口：{course['url']}")
        self.assertEqual(course["entryRel"], "pack/lesson.html")
        code, _, raw_body = http_request(f"{self.base_url}{course['url']}?raw=1")
        self.assertEqual(code, 200)
        self.assertIn("<body>B</body>", raw_body.decode("utf-8"))

        # 2. 清单声明不存在的入口 HTML：必须返回 422 拒绝，绝不静默回退猜测 index.html
        bad_manifest_zip = Path(self._tmp.name) / "bad_manifest_r5.zip"
        with zipfile.ZipFile(bad_manifest_zip, "w") as zf:
            zf.writestr("pack/index.html", "<html><title>A</title><body>A</body></html>")
            zf.writestr("pack/inkbridge-manifest.json", json.dumps({"entryRelativePath": "missing.html"}))

        code, _, err_body = http_request(
            f"{self.base_url}/api/courses/upload",
            method="POST",
            data=bad_manifest_zip.read_bytes(),
            headers={"Content-Type": "application/zip", "X-InkBridge-Filename": "bad_manifest_r5.zip"},
        )
        self.assertEqual(code, 422, err_body.decode("utf-8", errors="replace"))

        # 3. 请求显式传入不存在的 X-InkBridge-Entry：同样返回 422，不静默回退
        code, _, err_body2 = http_request(
            f"{self.base_url}/api/courses/upload",
            method="POST",
            data=nested_zip.read_bytes(),
            headers={
                "Content-Type": "application/zip",
                "X-InkBridge-Filename": "nested_r5.zip",
                "X-InkBridge-Entry": "nonexistent.html",
            },
        )
        self.assertEqual(code, 422, err_body2.decode("utf-8", errors="replace"))

    def test_r6_html_parser_multi_attrs_esm_js_and_comment_exclusion(self) -> None:
        src = Path(self._tmp.name) / "media_r6"
        (src / "sub").mkdir(parents=True)
        (src / "media.html").write_text(
            '<!doctype html><html><head><title>媒体与模块课件</title>'
            '<link rel="stylesheet" href="theme.css"></head><body>'
            '<video poster="cover.jpg" src="lesson.mp4"></video>'
            '<script type="module" src="app.js"></script>'
            '<!-- <img src="old.png"><script src="dead.js"></script> -->'
            '</body></html>',
            encoding="utf-8",
        )
        (src / "app.js").write_text(
            '// import "./dead.js";\n'
            '/* import "./old.png"; */\n'
            'import "./lesson.js";\n'
            'export { helper } from "./sub/util.mjs";\n',
            encoding="utf-8",
        )
        (src / "lesson.js").write_text("export const x = 1;\n", encoding="utf-8")
        (src / "sub" / "util.mjs").write_text("export const helper = () => 42;\n", encoding="utf-8")
        (src / "theme.css").write_text(
            "/* background: url(old.png); */\n"
            "body { background: URL( cover.jpg ); }\n",
            encoding="utf-8",
        )
        for name in ("cover.jpg", "lesson.mp4", "old.png", "dead.js", "unrelated.txt"):
            (src / name).write_text("fixture", encoding="utf-8")

        res = push_to_ipad.push_path(src / "media.html", self.base_url, bundle_dir=True)
        self.assertTrue(res["ok"])
        bundle_dir = Path(res["response"]["course"]["bundleDir"])
        bundle_files = sorted(p.relative_to(bundle_dir).as_posix() for p in bundle_dir.rglob("*") if p.is_file())

        for required in ("media.html", "app.js", "lesson.js", "sub/util.mjs", "theme.css", "cover.jpg", "lesson.mp4", "inkbridge-manifest.json"):
            self.assertIn(required, bundle_files)
        for excluded in ("old.png", "dead.js", "unrelated.txt"):
            self.assertNotIn(excluded, bundle_files)

    def test_r2_library_optimistic_lock_conflict_contract(self) -> None:
        # 1. 预置无 _rev 的旧版书架（模拟历史状态）
        legacy_lib = {"notes": [{"id": "A", "title": "Lesson A", "starred": False}]}
        code, _, _ = http_request(
            f"{self.base_url}/api/storage/library",
            method="PUT",
            data=json.dumps(legacy_lib).encode("utf-8"),
            headers={"Content-Type": "application/json"},
        )
        self.assertEqual(code, 200)

        # 2. 标签页 A 基于 rev=0 新建 Fresh Note 并提交 _rev=1 -> 成功
        tab_a_lib = {
            "_rev": 1,
            "notes": [
                {"id": "A", "title": "Lesson A", "starred": False},
                {"id": "Fresh", "title": "Fresh Note", "starred": False},
            ],
        }
        code, _, body_a = http_request(
            f"{self.base_url}/api/storage/library",
            method="PUT",
            data=json.dumps(tab_a_lib).encode("utf-8"),
            headers={"Content-Type": "application/json", "X-InkBridge-Base-Rev": "0"},
        )
        self.assertEqual(code, 200)
        self.assertEqual(json.loads(body_a.decode("utf-8")).get("rev"), 1)

        # 3. 未刷新的旧标签页 B 仍基于 rev=0 收藏 Lesson A -> 必须返回 409 Conflict 且携带服务端最新 2 条笔记
        tab_b_stale = {
            "_rev": 1,
            "notes": [{"id": "A", "title": "Lesson A", "starred": True}],
        }
        code, _, body_b = http_request(
            f"{self.base_url}/api/storage/library",
            method="PUT",
            data=json.dumps(tab_b_stale).encode("utf-8"),
            headers={"Content-Type": "application/json", "X-InkBridge-Base-Rev": "0"},
        )
        self.assertEqual(code, 409)
        conflict = json.loads(body_b.decode("utf-8"))
        self.assertTrue(conflict["conflict"])
        self.assertEqual(conflict["currentRev"], 1)
        self.assertEqual([n["title"] for n in conflict["current"]["notes"]], ["Lesson A", "Fresh Note"])

        # 4. 标签页 B 基于 currentRev=1 合并后提交 _rev=2 -> 成功且同时保留 Fresh Note 与星标
        merged = {
            "_rev": 2,
            "notes": [
                {"id": "A", "title": "Lesson A", "starred": True},
                {"id": "Fresh", "title": "Fresh Note", "starred": False},
            ],
        }
        code, _, body_ok = http_request(
            f"{self.base_url}/api/storage/library",
            method="PUT",
            data=json.dumps(merged).encode("utf-8"),
            headers={"Content-Type": "application/json", "X-InkBridge-Base-Rev": "1"},
        )
        self.assertEqual(code, 200)
        self.assertEqual(json.loads(body_ok.decode("utf-8")).get("rev"), 2)

    def test_n9_multiline_js_imports_and_string_literal_exclusion(self) -> None:
        src = Path(self._tmp.name) / "multi_n9"
        (src / "sub").mkdir(parents=True)
        (src / "multi.html").write_text(
            '<!doctype html><html><head><title>多行模块测试</title></head>'
            '<body><script type="module" src="multi.js"></script></body></html>',
            encoding="utf-8",
        )
        (src / "multi.js").write_text(
            "import {\n  draw,\n  helper as h\n} from './draw.js';\n"
            "import defVal, { item } from './combo.js';\n"
            "import * as ns from './ns.mjs';\n"
            "export {\n  alpha\n} from './reexport.js';\n"
            "export * from './star.js';\n"
            "import './side.js';\n"
            "const lazy = () => import('./dyn.js');\n"
            "const sample = \"import './example.js'\";\n"
            "const tpl = `import './fake_tpl.js' and ${await import('./interp.js')}`;\n"
            "const rx = /import '.\\/fake_regex.js'/;\n"
            "obj.import('./fake_method.js');\n"
            "// import './fake_line_comment.js';\n"
            "/* import './fake_block_comment.js'; */\n"
            "draw();\n",
            encoding="utf-8",
        )
        real_files = [
            "draw.js",
            "combo.js",
            "ns.mjs",
            "reexport.js",
            "star.js",
            "side.js",
            "dyn.js",
            "interp.js",
        ]
        fake_files = [
            "example.js",
            "fake_tpl.js",
            "fake_regex.js",
            "fake_method.js",
            "fake_line_comment.js",
            "fake_block_comment.js",
        ]
        for fname in real_files + fake_files:
            (src / fname).write_text(f"export const tag = '{fname}';\n", encoding="utf-8")

        res = push_to_ipad.push_path(src / "multi.html", self.base_url, bundle_dir=True)
        self.assertTrue(res["ok"])
        bundle_dir = Path(res["response"]["course"]["bundleDir"])
        bundle_files = sorted(p.relative_to(bundle_dir).as_posix() for p in bundle_dir.rglob("*") if p.is_file())

        for required in ["multi.html", "multi.js", "inkbridge-manifest.json", *real_files]:
            self.assertIn(required, bundle_files)
        for excluded in fake_files:
            self.assertNotIn(excluded, bundle_files)

    def test_n13_zip_with_root_dotfile_opens_manifest_entry(self) -> None:
        hidden_zip = Path(self._tmp.name) / "hidden_n13.zip"
        with zipfile.ZipFile(hidden_zip, "w") as zf:
            zf.writestr(".gitignore", "*.tmp\n")
            zf.writestr(".env.example", "DEMO=1\n")
            zf.writestr("pack/index.html", "<html><title>A</title><body>A</body></html>")
            zf.writestr("pack/lesson.html", "<html><title>B</title><body>B</body></html>")
            zf.writestr("pack/inkbridge-manifest.json", json.dumps({"entryRelativePath": "lesson.html"}))

        res = push_to_ipad.push_path(hidden_zip, self.base_url)
        self.assertTrue(res["ok"])
        course = res["response"]["course"]
        self.assertEqual(course["entryRel"], "pack/lesson.html")
        self.assertTrue(course["url"].endswith("/pack/lesson.html"))
        code, _, raw = http_request(f"{self.base_url}{course['url']}?raw=1")
        self.assertEqual(code, 200)
        self.assertIn("<body>B</body>", raw.decode("utf-8"))

    def test_ai_models_discovery_proxy_all_providers(self) -> None:
        received_requests: list[dict[str, Any]] = []

        class MockModelsHandler(BaseHTTPRequestHandler):
            def log_message(self, fmt: str, *args: Any) -> None:
                return

            def do_GET(self) -> None:
                parsed = urllib.parse.urlsplit(self.path)
                received_requests.append({
                    "path": parsed.path,
                    "query": parsed.query,
                    "auth": self.headers.get("Authorization"),
                    "x_api_key": self.headers.get("x-api-key"),
                    "anthropic_ver": self.headers.get("anthropic-version"),
                })
                if parsed.path == "/v1/models" and self.headers.get("anthropic-version"):
                    payload = {
                        "data": [
                            {"id": "claude-3-5-haiku-20241022", "display_name": "Claude 3.5 Haiku"},
                            {"id": "claude-sonnet-4-20250514", "display_name": "Claude Sonnet 4"},
                        ]
                    }
                elif parsed.path == "/v1/models":
                    payload = {
                        "data": [
                            {"id": "text-embedding-3-large", "owned_by": "openai"},
                            {"id": "gpt-4o", "owned_by": "openai"},
                            {"id": "gpt-4o", "owned_by": "openai"},
                            {"id": "gpt-4.1-mini", "owned_by": "openai"},
                        ]
                    }
                elif parsed.path == "/v1beta/models":
                    payload = {
                        "models": [
                            {
                                "name": "models/gemini-2.5-pro",
                                "displayName": "Gemini 2.5 Pro",
                                "supportedGenerationMethods": ["generateContent", "countTokens"],
                            },
                            {
                                "name": "models/text-embedding-004",
                                "displayName": "Embedding 004",
                                "supportedGenerationMethods": ["embedContent"],
                            },
                        ]
                    }
                else:
                    self.send_response(404)
                    self.end_headers()
                    return

                body = json.dumps(payload, ensure_ascii=False).encode("utf-8")
                self.send_response(200)
                self.send_header("Content-Type", "application/json; charset=utf-8")
                self.send_header("Content-Length", str(len(body)))
                self.end_headers()
                self.wfile.write(body)

        srv = ThreadingHTTPServer(("127.0.0.1", 0), MockModelsHandler)
        th = threading.Thread(target=srv.serve_forever, daemon=True)
        th.start()
        try:
            mock_base = f"http://127.0.0.1:{srv.server_address[1]}"

            # 1. OpenAI 兼容（自动去掉末尾 /chat/completions，去重且对话视觉模型优先于 embedding）
            code, _, body = http_request(
                f"{self.base_url}/api/ai/models",
                method="POST",
                data=json.dumps({
                    "provider": "openAICompatible",
                    "baseUrl": f"{mock_base}/v1/chat/completions",
                    "apiKey": "sk-test-secret",
                }).encode("utf-8"),
                headers={"Content-Type": "application/json"},
            )
            self.assertEqual(code, 200, body.decode("utf-8", errors="replace"))
            oa = json.loads(body.decode("utf-8"))
            self.assertTrue(oa["ok"])
            oa_ids = [m["id"] for m in oa["models"]]
            self.assertEqual(oa_ids, ["gpt-4.1-mini", "gpt-4o", "text-embedding-3-large"])
            self.assertEqual(received_requests[-1]["auth"], "Bearer sk-test-secret")

            # 2. Gemini 原生（过滤仅支持 generateContent，去掉 models/ 前缀）
            code, _, body = http_request(
                f"{self.base_url}/api/ai/models",
                method="POST",
                data=json.dumps({
                    "provider": "geminiNative",
                    "baseUrl": mock_base,
                    "apiKey": "gem-secret-key",
                }).encode("utf-8"),
                headers={"Content-Type": "application/json"},
            )
            self.assertEqual(code, 200, body.decode("utf-8", errors="replace"))
            gm = json.loads(body.decode("utf-8"))
            self.assertTrue(gm["ok"])
            self.assertEqual([m["id"] for m in gm["models"]], ["gemini-2.5-pro"])
            self.assertEqual(gm["models"][0]["displayName"], "Gemini 2.5 Pro")
            self.assertIn("key=gem-secret-key", received_requests[-1]["query"])

            # 3. Anthropic 兼容（自动携带 x-api-key 与 anthropic-version）
            code, _, body = http_request(
                f"{self.base_url}/api/ai/models",
                method="POST",
                data=json.dumps({
                    "provider": "anthropicCompatible",
                    "baseUrl": f"{mock_base}/v1/messages",
                    "apiKey": "ant-secret-key",
                }).encode("utf-8"),
                headers={"Content-Type": "application/json"},
            )
            self.assertEqual(code, 200, body.decode("utf-8", errors="replace"))
            an = json.loads(body.decode("utf-8"))
            self.assertTrue(an["ok"])
            self.assertEqual([m["id"] for m in an["models"]], ["claude-3-5-haiku-20241022", "claude-sonnet-4-20250514"])
            self.assertEqual(received_requests[-1]["x_api_key"], "ant-secret-key")
            self.assertEqual(received_requests[-1]["anthropic_ver"], "2023-06-01")

            # 4. 非法协议拒绝（400），且磁盘上绝不落盘任何 API Key
            code, _, _ = http_request(
                f"{self.base_url}/api/ai/models",
                method="POST",
                data=json.dumps({"provider": "openai", "baseUrl": "file:///etc/passwd"}).encode("utf-8"),
                headers={"Content-Type": "application/json"},
            )
            self.assertEqual(code, 400)
            for saved_file in self.data_dir.rglob("*"):
                if saved_file.is_file():
                    content = saved_file.read_text(encoding="utf-8", errors="ignore")
                    self.assertNotIn("sk-test-secret", content)
                    self.assertNotIn("gem-secret-key", content)
                    self.assertNotIn("ant-secret-key", content)
        finally:
            srv.shutdown()
            srv.server_close()


class TestDeployScript(unittest.TestCase):
    def test_shell_syntax_and_help(self) -> None:
        script = TOOLS_DIR / "deploy_to_ipad.sh"
        self.assertTrue(script.is_file())
        syntax = subprocess.run(["bash", "-n", str(script)], capture_output=True, text=True, check=False)
        self.assertEqual(syntax.returncode, 0, syntax.stderr)

        help_res = subprocess.run(["bash", str(script), "--help"], capture_output=True, text=True, check=False)
        self.assertEqual(help_res.returncode, 0, help_res.stderr)
        self.assertIn("--udid <UDID>", help_res.stdout)


if __name__ == "__main__":
    unittest.main(verbosity=2)
