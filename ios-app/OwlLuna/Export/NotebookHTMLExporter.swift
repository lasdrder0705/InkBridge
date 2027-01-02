import Foundation
import PencilKit
import UIKit

/// 将原生纸张 / PDF 笔记本导出为离线自包含单文件 `.html`：
/// - 每页复用 `PageSVG` 嵌入式矢量渲染（完整保留 PDF 底图、纸张底纹、用户手写矢量笔迹、荧光笔、便签、胶带与文本框）；
/// - 内置克制书斋风阅读器（可折叠目录页码导航、缩放控制、键盘翻页、离线打印分页），零 emoji、零外部 CDN 依赖。
enum NotebookHTMLExporter {
    struct Options: Sendable, Equatable {
        var paper: Bool = true
        var evenHighlights: Bool = EvenHighlights.isOn
        var includeTableOfContents: Bool = true
    }

    static func export(
        _ input: NotebookExporter.Input,
        options: Options = Options(),
        progress: @escaping @Sendable (Double) async -> Void = { _ in }
    ) async throws -> URL {
        try await ExportFolder.make(.export) { directory in
            try Task.checkCancellation()
            let url = directory.appending(path: NotebookExporter.fileName(input.title, extension: "html"))
            let data = try await buildHTMLData(input, options: options, progress: progress)
            try Task.checkCancellation()
            try data.write(to: url, options: .atomic)
            await progress(1.0)
            return url
        }
    }

    static func buildHTMLData(
        _ input: NotebookExporter.Input,
        options: Options = Options(),
        progress: (@Sendable (Double) async -> Void)? = nil
    ) async throws -> Data {
        let pages = input.pages
        let assets = input.package.assetsDirectory
        let links = LinkTitles(pages: input.allPages)
        let numbers = input.numbers
        let total = max(pages.count, 1)

        var svgOptions = NotebookExporter.Options()
        svgOptions.paper = options.paper
        svgOptions.evenHighlights = options.evenHighlights

        struct RenderedPage {
            let index: Int
            let displayNumber: Int
            let label: String
            let width: CGFloat
            let height: CGFloat
            let inlineSVG: String
        }

        var rendered: [RenderedPage] = []
        rendered.reserveCapacity(pages.count)

        for (index, page) in pages.enumerated() {
            try Task.checkCancellation()
            let number = numbers[page.id] ?? (index + 1)
            let label = page.bookmarkTitle(number: number)
            let ink = input.ink(for: page)
            let resolvedPage = Whiteboard.whole(page, ink: ink)

            let svgString: String = autoreleasepool {
                let rawData = PageSVG.data(
                    for: resolvedPage,
                    ink: ink,
                    assets: assets,
                    title: input.allPages.count == 1 ? input.title : "\(input.title) — \(label)",
                    options: svgOptions,
                    links: links
                )
                return stripXMLDeclaration(from: String(decoding: rawData, as: UTF8.self))
            }

            rendered.append(RenderedPage(
                index: index,
                displayNumber: number,
                label: label,
                width: max(1, resolvedPage.size.width),
                height: max(1, resolvedPage.size.height),
                inlineSVG: svgString
            ))

            if let progress {
                await progress(Double(index + 1) / Double(total) * 0.92)
            }
        }

        try Task.checkCancellation()

        let escapedTitle = escapeHTML(input.title.isEmpty ? "未命名笔记" : input.title)
        let pageCount = rendered.count
        let showSidebarByDefault = options.includeTableOfContents && pageCount > 1

        var tocItemsHTML = ""
        for item in rendered {
            let escapedLabel = escapeHTML(item.label)
            tocItemsHTML += """
            <a class="toc-item\(item.index == 0 ? " is-active" : "")" href="#page-\(item.index + 1)" data-page-link="\(item.index + 1)">
              <span class="toc-num">\(item.displayNumber)</span>
              <span class="toc-label">\(escapedLabel)</span>
            </a>\n
            """
        }

        var pagesHTML = ""
        for item in rendered {
            let escapedLabel = escapeHTML(item.label)
            let widthText = String(format: "%.2f", item.width)
            let heightText = String(format: "%.2f", item.height)
            pagesHTML += """
            <section class="page-frame" id="page-\(item.index + 1)" data-page-index="\(item.index + 1)" data-page-number="\(item.displayNumber)">
              <div class="page-meta">
                <span>\(escapedLabel)</span>
                <span class="page-meta-num">第 \(item.displayNumber) 页 / 共 \(pageCount) 页</span>
              </div>
              <div class="page-sheet" style="aspect-ratio: \(widthText) / \(heightText); max-width: \(widthText)px;">
                \(item.inlineSVG)
              </div>
            </section>\n
            """
        }

        let html = """
        <!DOCTYPE html>
        <html lang="zh-CN">
        <head>
        <meta charset="utf-8">
        <meta name="viewport" content="width=device-width, initial-scale=1">
        <meta name="generator" content="InkBridge">
        <title>\(escapedTitle)</title>
        <style>
        :root {
          --bg-desk: #f3f1ec;
          --surface: #ffffff;
          --surface-subtle: #f7f5f0;
          --line: rgba(24, 28, 36, 0.10);
          --line-strong: rgba(24, 28, 36, 0.18);
          --ink: #1b1f27;
          --ink-secondary: #5c6472;
          --accent: #1d5fd6;
          --accent-soft: rgba(29, 95, 214, 0.10);
          --zoom: 1;
        }
        * { box-sizing: border-box; }
        html, body {
          margin: 0;
          padding: 0;
          background: var(--bg-desk);
          color: var(--ink);
          font-family: -apple-system, BlinkMacSystemFont, "PingFang SC", "Hiragino Sans GB", "Microsoft YaHei", sans-serif;
          -webkit-font-smoothing: antialiased;
        }
        .topbar {
          position: sticky;
          top: 0;
          z-index: 100;
          height: 52px;
          padding: 0 18px;
          display: flex;
          align-items: center;
          justify-content: space-between;
          gap: 12px;
          background: rgba(255, 255, 255, 0.90);
          backdrop-filter: blur(14px);
          -webkit-backdrop-filter: blur(14px);
          border-bottom: 1px solid var(--line);
        }
        .topbar-left, .topbar-right {
          display: flex;
          align-items: center;
          gap: 8px;
          min-width: 0;
        }
        .doc-title {
          font-size: 15px;
          font-weight: 600;
          color: var(--ink);
          white-space: nowrap;
          overflow: hidden;
          text-overflow: ellipsis;
          max-width: 42vw;
        }
        .page-counter {
          font-size: 12.5px;
          font-variant-numeric: tabular-nums;
          color: var(--ink-secondary);
          padding: 3px 9px;
          border-radius: 999px;
          background: var(--surface-subtle);
          border: 1px solid var(--line);
          white-space: nowrap;
        }
        .btn {
          appearance: none;
          border: 1px solid var(--line);
          background: var(--surface);
          color: var(--ink);
          height: 30px;
          padding: 0 10px;
          border-radius: 8px;
          font-size: 12.5px;
          font-weight: 500;
          cursor: pointer;
          display: inline-flex;
          align-items: center;
          justify-content: center;
          gap: 5px;
          white-space: nowrap;
        }
        .btn:hover { background: var(--surface-subtle); border-color: var(--line-strong); }
        .btn-primary {
          background: var(--accent);
          border-color: var(--accent);
          color: #ffffff;
        }
        .btn-primary:hover { background: #174fb6; border-color: #174fb6; }
        .zoom-group {
          display: inline-flex;
          align-items: center;
          border: 1px solid var(--line);
          border-radius: 8px;
          overflow: hidden;
          background: var(--surface);
        }
        .zoom-group .btn {
          border: none;
          border-radius: 0;
          height: 28px;
          padding: 0 8px;
        }
        .zoom-label {
          font-size: 12px;
          font-variant-numeric: tabular-nums;
          color: var(--ink-secondary);
          min-width: 44px;
          text-align: center;
        }
        .workspace {
          display: flex;
          min-height: calc(100vh - 52px);
        }
        .toc {
          width: 224px;
          flex: 0 0 224px;
          position: sticky;
          top: 52px;
          height: calc(100vh - 52px);
          overflow-y: auto;
          padding: 14px 10px 24px;
          background: rgba(255, 255, 255, 0.72);
          border-right: 1px solid var(--line);
        }
        .toc.is-hidden { display: none; }
        .toc-heading {
          font-size: 11px;
          font-weight: 600;
          letter-spacing: 0.06em;
          color: var(--ink-secondary);
          padding: 4px 10px 10px;
          text-transform: uppercase;
        }
        .toc-item {
          display: flex;
          align-items: center;
          gap: 9px;
          padding: 7px 10px;
          border-radius: 8px;
          text-decoration: none;
          color: var(--ink);
          font-size: 13px;
          margin-bottom: 2px;
        }
        .toc-item:hover { background: var(--surface-subtle); }
        .toc-item.is-active {
          background: var(--accent-soft);
          color: var(--accent);
          font-weight: 600;
        }
        .toc-num {
          font-size: 11.5px;
          font-variant-numeric: tabular-nums;
          min-width: 22px;
          height: 20px;
          border-radius: 6px;
          background: rgba(24, 28, 36, 0.06);
          display: inline-flex;
          align-items: center;
          justify-content: center;
          flex-shrink: 0;
        }
        .toc-item.is-active .toc-num {
          background: var(--accent);
          color: #ffffff;
        }
        .toc-label {
          overflow: hidden;
          text-overflow: ellipsis;
          white-space: nowrap;
        }
        .canvas-stage {
          flex: 1 1 auto;
          padding: 28px 24px 64px;
          display: flex;
          flex-direction: column;
          align-items: center;
          gap: 28px;
          overflow-x: auto;
        }
        .page-frame {
          width: min(100%, calc(880px * var(--zoom)));
          display: flex;
          flex-direction: column;
          align-items: center;
          gap: 8px;
          scroll-margin-top: 72px;
        }
        .page-meta {
          width: 100%;
          display: flex;
          justify-content: space-between;
          align-items: center;
          font-size: 12px;
          color: var(--ink-secondary);
          padding: 0 2px;
        }
        .page-meta-num { font-variant-numeric: tabular-nums; }
        .page-sheet {
          width: 100%;
          max-width: none !important;
          background: #ffffff;
          border-radius: 6px;
          box-shadow: 0 1px 2px rgba(15, 23, 42, 0.06), 0 10px 28px rgba(15, 23, 42, 0.08);
          border: 1px solid rgba(15, 23, 42, 0.08);
          overflow: hidden;
        }
        .page-sheet > svg {
          display: block;
          width: 100%;
          height: auto;
        }
        @media (max-width: 820px) {
          .toc { display: none; }
          .toc.is-open-mobile {
            display: block;
            position: fixed;
            left: 0;
            top: 52px;
            z-index: 95;
            box-shadow: 4px 0 24px rgba(0, 0, 0, 0.12);
          }
          .canvas-stage { padding: 18px 12px 48px; }
        }
        @media print {
          html, body { background: #ffffff; }
          .topbar, .toc, .page-meta { display: none !important; }
          .workspace { display: block; }
          .canvas-stage { padding: 0; gap: 0; display: block; }
          .page-frame {
            width: 100% !important;
            margin: 0;
            break-after: page;
            page-break-after: always;
          }
          .page-frame:last-child {
            break-after: auto;
            page-break-after: auto;
          }
          .page-sheet {
            box-shadow: none;
            border: none;
            border-radius: 0;
          }
        }
        </style>
        </head>
        <body>
        <header class="topbar">
          <div class="topbar-left">
            \(pageCount > 1 ? "<button class=\"btn\" type=\"button\" id=\"toggleTocBtn\">目录</button>" : "")
            <span class="doc-title">\(escapedTitle)</span>
            <span class="page-counter" id="pageCounter">1 / \(pageCount)</span>
          </div>
          <div class="topbar-right">
            <div class="zoom-group" aria-label="缩放">
              <button class="btn" type="button" id="zoomOutBtn" title="缩小">−</button>
              <span class="zoom-label" id="zoomLabel">100%</span>
              <button class="btn" type="button" id="zoomInBtn" title="放大">+</button>
            </div>
            <button class="btn btn-primary" type="button" onclick="window.print()">打印</button>
          </div>
        </header>
        <div class="workspace">
          \(pageCount > 1 ? """
          <aside class="toc\(showSidebarByDefault ? "" : " is-hidden")" id="tocPanel">
            <div class="toc-heading">页面目录（\(pageCount) 页）</div>
            \(tocItemsHTML)
          </aside>
          """ : "")
          <main class="canvas-stage" id="canvasStage">
            \(pagesHTML)
          </main>
        </div>
        <script>
        (() => {
          const total = \(pageCount);
          const pages = Array.from(document.querySelectorAll('.page-frame'));
          const links = Array.from(document.querySelectorAll('[data-page-link]'));
          const counter = document.getElementById('pageCounter');
          const toc = document.getElementById('tocPanel');
          const toggleBtn = document.getElementById('toggleTocBtn');
          let current = 1;
          let zoom = 1;

          function applyZoom(next) {
            zoom = Math.max(0.6, Math.min(2.0, Math.round(next * 10) / 10));
            document.documentElement.style.setProperty('--zoom', String(zoom));
            const label = document.getElementById('zoomLabel');
            if (label) label.textContent = Math.round(zoom * 100) + '%';
          }
          document.getElementById('zoomInBtn')?.addEventListener('click', () => applyZoom(zoom + 0.1));
          document.getElementById('zoomOutBtn')?.addEventListener('click', () => applyZoom(zoom - 0.1));

          toggleBtn?.addEventListener('click', () => {
            if (!toc) return;
            if (window.innerWidth <= 820) {
              toc.classList.toggle('is-open-mobile');
            } else {
              toc.classList.toggle('is-hidden');
            }
          });

          function setActive(index) {
            current = index;
            if (counter) counter.textContent = index + ' / ' + total;
            links.forEach((a) => {
              a.classList.toggle('is-active', Number(a.dataset.pageLink) === index);
            });
          }

          if ('IntersectionObserver' in window && pages.length > 0) {
            const io = new IntersectionObserver((entries) => {
              let best = null;
              for (const entry of entries) {
                if (entry.isIntersecting && (!best || entry.intersectionRatio > best.intersectionRatio)) {
                  best = entry;
                }
              }
              if (best) setActive(Number(best.target.dataset.pageIndex) || 1);
            }, { threshold: [0.2, 0.5, 0.8] });
            pages.forEach((p) => io.observe(p));
          }

          window.addEventListener('keydown', (e) => {
            if (e.target && (e.target.tagName === 'INPUT' || e.target.tagName === 'TEXTAREA')) return;
            if ((e.key === 'ArrowRight' || e.key === 'PageDown') && current < total) {
              pages[current]?.scrollIntoView({ behavior: 'smooth', block: 'start' });
            } else if ((e.key === 'ArrowLeft' || e.key === 'PageUp') && current > 1) {
              pages[current - 2]?.scrollIntoView({ behavior: 'smooth', block: 'start' });
            }
          });
        })();
        </script>
        </body>
        </html>
        """

        return Data(html.utf8)
    }

    private static func stripXMLDeclaration(from svg: String) -> String {
        guard svg.hasPrefix("<?xml"), let range = svg.range(of: "?>") else { return svg }
        return String(svg[range.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func escapeHTML(_ raw: String) -> String {
        raw
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }
}
