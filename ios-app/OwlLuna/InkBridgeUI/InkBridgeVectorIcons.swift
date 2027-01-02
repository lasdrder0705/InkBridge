import SwiftUI

// MARK: - 墨页（InkBridge）52 枚定制线性图标（1:1 复刻 design/design-tokens.json & icons.svg）

/// 全部 52 枚定制线性图标标识符（32 核心 + 20 辅助，24×24 viewBox，1.75pt 圆角描边）。
public enum InkBridgeIconName: String, CaseIterable, Hashable, Sendable {
    // MARK: 核心 32
    case library = "library"
    case share = "share"
    case undo = "undo"
    case redo = "redo"
    case text = "text"
    case pen = "pen"
    case fountainPen = "fountain-pen"
    case monoline = "monoline"
    case pencil = "pencil"
    case highlighter = "highlighter"
    case watercolor = "watercolor"
    case crayon = "crayon"
    case reed = "reed"
    case eraserPartial = "eraser-partial"
    case eraserWhole = "eraser-whole"
    case lasso = "lasso"
    case lassoRect = "lasso-rect"
    case tape = "tape"
    case stickyNote = "sticky-note"
    case laserDot = "laser-dot"
    case laserTrail = "laser-trail"
    case ruler = "ruler"
    case aiSpark = "ai-spark"
    case insert = "insert"
    case pages = "pages"
    case projector = "projector"
    case settings = "settings"
    case lanPush = "lan-push"
    case search = "search"
    case gridView = "grid-view"
    case listView = "list-view"
    case star = "star"
    case folderDivider = "folder-divider"
    case trash = "trash"

    // MARK: 辅助 20
    case chevronLeft = "chevron-left"
    case chevronRight = "chevron-right"
    case chevronDown = "chevron-down"
    case close = "close"
    case plus = "plus"
    case check = "check"
    case copy = "copy"
    case pasteCanvas = "paste-canvas"
    case chat = "chat"
    case importDoc = "import"
    case note = "note"
    case clock = "clock"
    case tray = "tray"
    case sort = "sort"
    case grip = "grip"
    case more = "more"
    case squeeze = "squeeze"
    case doubleTap = "double-tap"
    case barrelRoll = "barrel-roll"
    case hover = "hover"
    case fullscreen = "fullscreen"
    case exitFullscreen = "exit-fullscreen"
    case aiTutor = "ai-tutor"
    case qaDesk = "qa-desk"
    case addImage = "add-image"
    case audioMic = "audio-mic"
    case timer = "timer"
    case diagnostics = "diagnostics"
    case play = "play"
    case pause = "pause"
    case stop = "stop"
    case rotateReset = "rotate-reset"
    case customize = "customize"

    /// 原始 `design/design-tokens.json` 中完全一致的 SVG `path d` 数组（viewBox `0 0 24 24`）。
    public var svgPathStrings: [String] {
        switch self {
        // 核心 32
        case .library:
            return [
                "M5.75 4.75h2a1 1 0 0 1 1 1v12.5a1 1 0 0 1-1 1h-2a1 1 0 0 1-1-1V5.75a1 1 0 0 1 1-1z",
                "M11.75 7.75h2a1 1 0 0 1 1 1v9.5a1 1 0 0 1-1 1h-2a1 1 0 0 1-1-1v-9.5a1 1 0 0 1 1-1z",
                "M16.1 7.1l2.6-.7 2.95 11.05-2.6.7z",
                "M4.75 15.75h4"
            ]
        case .share:
            return [
                "M8.75 9.25H7.5a2 2 0 0 0-2 2v7a2 2 0 0 0 2 2h9a2 2 0 0 0 2-2v-7a2 2 0 0 0-2-2h-1.25",
                "M12 3.75v10.5",
                "M8.75 7 12 3.75 15.25 7"
            ]
        case .undo:
            return [
                "M9 14.25 4.75 10 9 5.75",
                "M4.75 10h9.5a5 5 0 0 1 0 10H11.5"
            ]
        case .redo:
            return [
                "M15 14.25 19.25 10 15 5.75",
                "M19.25 10h-9.5a5 5 0 0 0 0 10h2.75"
            ]
        case .text:
            return [
                "M5.25 7V5.25h13.5V7",
                "M12 5.25v13.5",
                "M9.5 18.75h5"
            ]
        case .pen:
            return [
                "M15.2 4.3a2.2 2.2 0 0 1 3.1 0l1.4 1.4a2.2 2.2 0 0 1 0 3.1L9.5 19l-5 .5.5-5z",
                "M13.5 6l4.5 4.5"
            ]
        case .fountainPen:
            return [
                "M12 3.25l4.75 6.25-1.75 7H9l-1.75-7z",
                "M12 3.25v6.75",
                "M11 11.25a1 1 0 1 0 2 0 1 1 0 1 0-2 0",
                "M9 16.5h6v2.75a1.5 1.5 0 0 1-1.5 1.5h-3A1.5 1.5 0 0 1 9 19.25z"
            ]
        case .monoline:
            return [
                "M14.5 3.75l2.75 2.75-5.5 5.5H9V9.25z",
                "M9 12l-1.5 1.5",
                "M3.5 18c1.9-2.5 3.6-2.5 5.5 0s3.6 2.5 5.5 0 3.6-2.5 5.5 0"
            ]
        case .pencil:
            return [
                "M16.25 3.75l4 4L8.75 19.25l-5 1 1-5z",
                "M14 6l4 4",
                "M4.75 15.25l4 4"
            ]
        case .highlighter:
            return [
                "M15.25 4.25l4.5 4.5-8.5 8.5H8.5l-1.75-1.75v-2.75z",
                "M12.75 6.75l4.5 4.5",
                "M6.75 15.5l-3 3h4.5l1.25-1.25",
                "M13 20.25h7.25"
            ]
        case .watercolor:
            return [
                "M20.25 3.75 14.5 9.5",
                "M13.25 8.25l2.5 2.5-2 2-2.5-2.5z",
                "M11.25 10.25c-2.5-.25-4.25 1.3-4.6 3.5-.25 1.7-1 2.9-2.4 3.75 4 1 8.4-.6 9.5-4.75",
                "M18.5 13.75s-2.25 2.55-2.25 4a2.25 2.25 0 0 0 4.5 0c0-1.45-2.25-4-2.25-4z"
            ]
        case .crayon:
            return [
                "M9 8.25l3-5 3 5",
                "M8.75 8.25h6.5v11.5a1 1 0 0 1-1 1h-4.5a1 1 0 0 1-1-1z",
                "M8.75 11.75h6.5",
                "M8.75 16.75h6.5"
            ]
        case .reed:
            return [
                "M19.25 3.25l1.5 1.5L10 15.5 8.5 14z",
                "M8.5 14 4 20l6-4.5",
                "M6.25 17.75l2.5-2.5",
                "M16.75 5.75l1.5 1.5"
            ]
        case .eraserPartial:
            return [
                "M13.1 4.65a2 2 0 0 1 2.83 0l3.42 3.42a2 2 0 0 1 0 2.83L11 19.25H7.4l-2.75-2.75a2 2 0 0 1 0-2.83z",
                "M8.9 9.2l6.1 6.05",
                "M14.5 19.25h5.75"
            ]
        case .eraserWhole:
            return [
                "M14.5 3.5a1.6 1.6 0 0 1 2.26 0l2.74 2.74a1.6 1.6 0 0 1 0 2.26l-6.7 6.7H9.92l-2.2-2.2a1.6 1.6 0 0 1 0-2.26z",
                "M10.8 7.45l4.9 4.85",
                "M3.75 19.25c1.5-1.75 3-1.75 4.5 0s3 1.75 4.5 0 3-1.75 4.5 0"
            ]
        case .lasso:
            return [
                "M12 4.75c4.56 0 8.25 2.35 8.25 5.25s-3.69 5.25-8.25 5.25S3.75 12.9 3.75 10 7.44 4.75 12 4.75z",
                "M6.5 14.6a1.4 1.4 0 1 0 2.8 0 1.4 1.4 0 1 0-2.8 0",
                "M7.6 16c-.5 1.3.1 2.3 1 2.9 1 .7.9 1.8-.3 2.35"
            ]
        case .lassoRect:
            return [
                "M4.25 8.5V5.75a1.5 1.5 0 0 1 1.5-1.5H8.5",
                "M15.5 4.25h2.75a1.5 1.5 0 0 1 1.5 1.5V8.5",
                "M19.75 15.5v2.75a1.5 1.5 0 0 1-1.5 1.5H15.5",
                "M8.5 19.75H5.75a1.5 1.5 0 0 1-1.5-1.5V15.5",
                "M10.75 4.25h2.5",
                "M10.75 19.75h2.5",
                "M4.25 10.75v2.5",
                "M19.75 10.75v2.5"
            ]
        case .tape:
            return [
                "M3.75 11a7.25 7.25 0 1 0 14.5 0 7.25 7.25 0 1 0-14.5 0",
                "M8.25 11a2.75 2.75 0 1 0 5.5 0 2.75 2.75 0 1 0-5.5 0",
                "M11 18.25h9.5l-1.25-1.6 1.25-1.6H17"
            ]
        case .stickyNote:
            return [
                "M5.25 4.25h13.5a1.5 1.5 0 0 1 1.5 1.5v8.75l-5.75 5.75H5.25a1.5 1.5 0 0 1-1.5-1.5v-13a1.5 1.5 0 0 1 1.5-1.5z",
                "M14.5 20.25v-4.25a1.5 1.5 0 0 1 1.5-1.5h4.25",
                "M7.75 9.25h8.5",
                "M7.75 13h5"
            ]
        case .laserDot:
            return [
                "M10.75 12a1.25 1.25 0 1 0 2.5 0 1.25 1.25 0 1 0-2.5 0",
                "M6.75 12a5.25 5.25 0 1 0 10.5 0 5.25 5.25 0 1 0-10.5 0",
                "M12 2.75v1.5",
                "M12 19.75v1.5",
                "M2.75 12h1.5",
                "M19.75 12h1.5"
            ]
        case .laserTrail:
            return [
                "M3.75 19.5c3-1 4.75-4 7.25-6.5s3.75-3.4 5.25-3.9",
                "M17 8a1.75 1.75 0 1 0 3.5 0 1.75 1.75 0 1 0-3.5 0",
                "M3.75 14.25c1-.6 1.9-1.4 2.65-2.4",
                "M8.75 8.5c.7-.75 1.4-1.4 2.1-1.9"
            ]
        case .ruler:
            return [
                "M3.9 15.6 15.6 3.9a1.2 1.2 0 0 1 1.7 0l2.8 2.8a1.2 1.2 0 0 1 0 1.7L8.4 20.1a1.2 1.2 0 0 1-1.7 0l-2.8-2.8a1.2 1.2 0 0 1 0-1.7z",
                "M7 12.5l1.75 1.75",
                "M9.5 10l1.1 1.1",
                "M12 7.5l1.75 1.75",
                "M14.5 5l1.1 1.1"
            ]
        case .aiSpark:
            return [
                "M10.5 3.5c.55 4.05 2.95 6.45 7 7-4.05.55-6.45 2.95-7 7-.55-4.05-2.95-6.45-7-7 4.05-.55 6.45-2.95 7-7z",
                "M18.25 15.25c.2 1.4.85 2.05 2.25 2.25-1.4.2-2.05.85-2.25 2.25-.2-1.4-.85-2.05-2.25-2.25 1.4-.2 2.05-.85 2.25-2.25z"
            ]
        case .insert:
            return [
                "M7 4.75h10A2.25 2.25 0 0 1 19.25 7v10A2.25 2.25 0 0 1 17 19.25H7A2.25 2.25 0 0 1 4.75 17V7A2.25 2.25 0 0 1 7 4.75z",
                "M12 8.5v7",
                "M8.5 12h7"
            ]
        case .pages:
            return [
                "M6.75 7.25h8.5a1.5 1.5 0 0 1 1.5 1.5v10.5a1.5 1.5 0 0 1-1.5 1.5h-8.5a1.5 1.5 0 0 1-1.5-1.5V8.75a1.5 1.5 0 0 1 1.5-1.5z",
                "M8.75 3.75h9a1.5 1.5 0 0 1 1.5 1.5v11",
                "M8.25 11.75h5.5",
                "M8.25 15h3.5"
            ]
        case .projector:
            return [
                "M7.5 16.25H5.25a1.5 1.5 0 0 1-1.5-1.5v-8.5a1.5 1.5 0 0 1 1.5-1.5h13.5a1.5 1.5 0 0 1 1.5 1.5v8.5a1.5 1.5 0 0 1-1.5 1.5H16.5",
                "M12 14.5l4 5H8z"
            ]
        case .settings:
            return [
                "M4 7.5h9",
                "M17 7.5h3",
                "M13 7.5a2 2 0 1 0 4 0 2 2 0 1 0-4 0",
                "M4 16.5h3",
                "M11 16.5h9",
                "M7 16.5a2 2 0 1 0 4 0 2 2 0 1 0-4 0"
            ]
        case .lanPush:
            return [
                "M2.75 8a13 13 0 0 1 18.5 0",
                "M5.75 11a8.8 8.8 0 0 1 12.5 0",
                "M12 13v7.25",
                "M9 17.25l3 3 3-3"
            ]
        case .search:
            return [
                "M4.25 10.5a6.25 6.25 0 1 0 12.5 0 6.25 6.25 0 1 0-12.5 0",
                "M15.25 15.25l4.5 4.5"
            ]
        case .gridView:
            return [
                "M5.5 4.75h3.75a.75.75 0 0 1 .75.75v3.75a.75.75 0 0 1-.75.75H5.5a.75.75 0 0 1-.75-.75V5.5a.75.75 0 0 1 .75-.75z",
                "M14.75 4.75h3.75a.75.75 0 0 1 .75.75v3.75a.75.75 0 0 1-.75.75h-3.75a.75.75 0 0 1-.75-.75V5.5a.75.75 0 0 1 .75-.75z",
                "M5.5 14h3.75a.75.75 0 0 1 .75.75v3.75a.75.75 0 0 1-.75.75H5.5a.75.75 0 0 1-.75-.75v-3.75a.75.75 0 0 1 .75-.75z",
                "M14.75 14h3.75a.75.75 0 0 1 .75.75v3.75a.75.75 0 0 1-.75.75h-3.75a.75.75 0 0 1-.75-.75v-3.75a.75.75 0 0 1 .75-.75z"
            ]
        case .listView:
            return [
                "M9 6.5h10.25",
                "M9 12h10.25",
                "M9 17.5h10.25",
                "M4.75 6.5h.01",
                "M4.75 12h.01",
                "M4.75 17.5h.01"
            ]
        case .star:
            return [
                "M12 4.25l2.35 4.76 5.25.77-3.8 3.7.9 5.23L12 16.24l-4.7 2.47.9-5.23-3.8-3.7 5.25-.77z"
            ]
        case .folderDivider:
            return [
                "M3.75 7.25a1.5 1.5 0 0 1 1.5-1.5h4l2 2h7.5a1.5 1.5 0 0 1 1.5 1.5v8.5a1.5 1.5 0 0 1-1.5 1.5H5.25a1.5 1.5 0 0 1-1.5-1.5z",
                "M3.75 10.75h16.5"
            ]
        case .trash:
            return [
                "M4.5 6.75h15",
                "M9.25 6.75v-1.5a1 1 0 0 1 1-1h3.5a1 1 0 0 1 1 1v1.5",
                "M6.25 6.75l.8 12a1.5 1.5 0 0 0 1.5 1.4h6.9a1.5 1.5 0 0 0 1.5-1.4l.8-12",
                "M10.25 10.5v6",
                "M13.75 10.5v6"
            ]

        // 辅助 20
        case .chevronLeft:
            return ["M14.5 6l-6 6 6 6"]
        case .chevronRight:
            return ["M9.5 6l6 6-6 6"]
        case .chevronDown:
            return ["M6 9.5l6 6 6-6"]
        case .close:
            return ["M6.5 6.5l11 11", "M17.5 6.5l-11 11"]
        case .plus:
            return ["M12 5.5v13", "M5.5 12h13"]
        case .check:
            return ["M5.5 12.5l4 4 9-9"]
        case .copy:
            return [
                "M9 9.25h8.5a1.5 1.5 0 0 1 1.5 1.5v8.5a1.5 1.5 0 0 1-1.5 1.5H9a1.5 1.5 0 0 1-1.5-1.5v-8.5A1.5 1.5 0 0 1 9 9.25z",
                "M15.25 6.75V5.5a1.5 1.5 0 0 0-1.5-1.5h-8.5a1.5 1.5 0 0 0-1.5 1.5v8.5a1.5 1.5 0 0 0 1.5 1.5H5.5"
            ]
        case .pasteCanvas:
            return [
                "M4.75 9V6.25a1.5 1.5 0 0 1 1.5-1.5H9",
                "M15 4.75h2.75a1.5 1.5 0 0 1 1.5 1.5V9",
                "M19.25 15v2.75a1.5 1.5 0 0 1-1.5 1.5H15",
                "M9 19.25H6.25a1.5 1.5 0 0 1-1.5-1.5V15",
                "M14.75 9.25 9.5 14.5",
                "M9.5 10v4.5H14"
            ]
        case .chat:
            return [
                "M5.75 5h12.5a1.5 1.5 0 0 1 1.5 1.5V15a1.5 1.5 0 0 1-1.5 1.5H11l-4.25 3.5v-3.5h-1A1.5 1.5 0 0 1 4.25 15V6.5A1.5 1.5 0 0 1 5.75 5z",
                "M8.5 9.5h7",
                "M8.5 12.5h4.5"
            ]
        case .importDoc:
            return [
                "M12 3.75v9.5",
                "M8.75 10 12 13.25 15.25 10",
                "M4.75 14.5v3.25a2 2 0 0 0 2 2h10.5a2 2 0 0 0 2-2V14.5"
            ]
        case .note:
            return [
                "M7 3.75h6.5l4.75 4.75v10.25a1.5 1.5 0 0 1-1.5 1.5H7a1.5 1.5 0 0 1-1.5-1.5V5.25A1.5 1.5 0 0 1 7 3.75z",
                "M13.5 3.75V8.5h4.75",
                "M8.75 13h6.5",
                "M8.75 16.5h4"
            ]
        case .clock:
            return [
                "M3.75 12a8.25 8.25 0 1 0 16.5 0 8.25 8.25 0 1 0-16.5 0",
                "M12 7.5V12l3 2"
            ]
        case .tray:
            return [
                "M4 13.5l2.2-7.1a1.5 1.5 0 0 1 1.43-1.15h8.74a1.5 1.5 0 0 1 1.43 1.15L20 13.5v4.75a1.5 1.5 0 0 1-1.5 1.5h-13a1.5 1.5 0 0 1-1.5-1.5z",
                "M4 13.5h4.25l1 2h5.5l1-2H20"
            ]
        case .sort:
            return [
                "M7.5 4.75v14.5",
                "M4.25 8 7.5 4.75 10.75 8",
                "M16.5 19.25V4.75",
                "M13.25 16l3.25 3.25L19.75 16"
            ]
        case .grip:
            return [
                "M9.5 7h.01", "M14.5 7h.01",
                "M9.5 12h.01", "M14.5 12h.01",
                "M9.5 17h.01", "M14.5 17h.01"
            ]
        case .more:
            return ["M6 12h.01", "M12 12h.01", "M18 12h.01"]
        case .squeeze:
            return [
                "M3.75 12h5.5",
                "M6.75 9l3 3-3 3",
                "M20.25 12h-5.5",
                "M17.25 9l-3 3 3 3",
                "M12 6.5v11"
            ]
        case .doubleTap:
            return [
                "M9 12a3 3 0 1 0 6 0 3 3 0 1 0-6 0",
                "M4.5 12a7.5 7.5 0 1 0 15 0 7.5 7.5 0 1 0-15 0"
            ]
        case .barrelRoll:
            return [
                "M19 12a7 7 0 1 1-2.05-4.95",
                "M17.25 3.5v3.75H13.5"
            ]
        case .hover:
            return [
                "M12 3.75v9",
                "M9.25 10 12 12.75 14.75 10",
                "M6.5 17.75a5.5 2 0 1 0 11 0 5.5 2 0 1 0-11 0"
            ]
        case .fullscreen:
            return [
                "M4.25 9.25V4.25h5",
                "M14.75 4.25h5v5",
                "M19.75 14.75v5h-5",
                "M9.25 19.75h-5v-5"
            ]
        case .exitFullscreen:
            return [
                "M9.25 4.25v5h-5",
                "M14.75 4.25v5h5",
                "M14.75 19.75v-5h5",
                "M9.25 19.75v-5h-5"
            ]
        case .aiTutor:
            // 白板讲题 / 粉笔讲台线性图标（左几何示意 + 右推导短线 + 讲台支架）
            return [
                "M4.75 4.25h14.5a1.5 1.5 0 0 1 1.5 1.5v8.75a1.5 1.5 0 0 1-1.5 1.5H4.75a1.5 1.5 0 0 1-1.5-1.5V5.75a1.5 1.5 0 0 1 1.5-1.5z",
                "M6.5 13l2.25-4.75L11 13z",
                "M13.75 9h4",
                "M13.75 12.25h3",
                "M8.75 19.75L11 16",
                "M15.25 19.75L13 16"
            ]
        case .qaDesk:
            // 问答对话气泡 + 画笔线性图标
            return [
                "M19.25 10.75V6.25a1.5 1.5 0 0 0-1.5-1.5h-12a1.5 1.5 0 0 0-1.5 1.5v8.25a1.5 1.5 0 0 0 1.5 1.5h1.25v3.25l3.75-3.25h1",
                "M7.5 8.75h6.5",
                "M7.5 11.75h3.75",
                "M18.2 12.8a1.45 1.45 0 0 1 2.05 2.05l-4.4 4.4-2.85.55.55-2.85z"
            ]
        case .addImage:
            // 添加图片：圆角相框 + 山峰轮廓 + 太阳圆点 + 右上加号
            return [
                "M14 4.75H6.25a2 2 0 0 0-2 2v10.5a2 2 0 0 0 2 2h11.5a2 2 0 0 0 2-2V11",
                "M8.25 9.25a1.25 1.25 0 1 0 2.5 0 1.25 1.25 0 1 0-2.5 0",
                "M4.75 16.5l4.25-4.25 2.8 2.8 2.45-2.45 4.75 4.4",
                "M18.25 3.75v5",
                "M15.75 6.25h5"
            ]
        case .audioMic:
            // 录音麦克风 + 两侧声波
            return [
                "M12 4.25a2.5 2.5 0 0 1 2.5 2.5v4.25a2.5 2.5 0 0 1-5 0V6.75a2.5 2.5 0 0 1 2.5-2.5z",
                "M6.75 10.75a5.25 5.25 0 0 0 10.5 0",
                "M12 16v3.75",
                "M9 19.75h6",
                "M3.75 9.25v3",
                "M20.25 9.25v3"
            ]
        case .timer:
            // 计时秒表：顶冠 + 圆形表盘 + 指针 + 右上侧键
            return [
                "M9.25 3.25h5.5",
                "M12 3.25v2.25",
                "M4.75 13a7.25 7.25 0 1 0 14.5 0 7.25 7.25 0 1 0-14.5 0",
                "M12 13l3-3",
                "M17.25 7.5l1.6-1.6"
            ]
        case .diagnostics:
            // 运行诊断与日志：圆角监测窗 + 心电波形
            return [
                "M5 5.25h14a1.75 1.75 0 0 1 1.75 1.75v10a1.75 1.75 0 0 1-1.75 1.75H5A1.75 1.75 0 0 1 3.25 17V7A1.75 1.75 0 0 1 5 5.25z",
                "M6 12.25h3l1.6-3.5 2.6 6.5 1.6-3h3.2"
            ]
        case .play:
            return ["M7.75 5.25l10.5 6.75-10.5 6.75z"]
        case .pause:
            return ["M8.25 5.5v13", "M15.75 5.5v13"]
        case .stop:
            return ["M6.75 6.75h10.5v10.5H6.75z"]
        case .rotateReset:
            return [
                "M6.5 8.5A7 7 0 1 1 5 13",
                "M5.25 5v3.75H9"
            ]
        case .customize:
            return [
                "M4.75 7.25h14.5",
                "M4.75 12h14.5",
                "M4.75 16.75h14.5",
                "M8.5 5.5v3.5",
                "M15.5 10.25v3.5",
                "M10.5 15v3.5"
            ]
        }
    }
}

// MARK: - 精确 SVG Path d 解析器（完整支持 M/L/H/V/C/S/Q/T/A/Z 与椭圆弧三次贝塞尔化）

public enum InkBridgeSVGPathParser {
    private static let cacheLock = NSLock()
    private nonisolated(unsafe) static var cachedPaths: [InkBridgeIconName: Path] = [:]

    /// 返回归一化到 24×24 viewBox 坐标系的缓存 `Path`。
    public static func unitPath(for icon: InkBridgeIconName) -> Path {
        cacheLock.lock()
        if let hit = cachedPaths[icon] {
            cacheLock.unlock()
            return hit
        }
        cacheLock.unlock()

        var combined = Path()
        for d in icon.svgPathStrings {
            parse(d: d, into: &combined)
        }

        cacheLock.lock()
        cachedPaths[icon] = combined
        cacheLock.unlock()
        return combined
    }

    public static func parse(d: String, into path: inout Path) {
        var scanner = SVGScanner(d)
        var current = CGPoint.zero
        var subpathStart = CGPoint.zero
        var lastCubicControl: CGPoint?
        var lastQuadControl: CGPoint?
        var command: Character?

        while true {
            scanner.skipSeparators()
            if scanner.isAtEnd { break }

            if let ch = scanner.peek(), ch.isLetter {
                command = ch
                scanner.advance()
            } else if command == nil {
                break
            }

            guard let activeCommand = command else { break }

            switch activeCommand {
            case "M", "m":
                guard let x = scanner.readNumber(), let y = scanner.readNumber() else { return }
                let target = activeCommand == "m"
                    ? CGPoint(x: current.x + x, y: current.y + y)
                    : CGPoint(x: x, y: y)
                path.move(to: target)
                current = target
                subpathStart = target
                lastCubicControl = nil
                lastQuadControl = nil
                // SVG 规范：M/m 后续坐标对隐式转为 L/l
                command = activeCommand == "m" ? "l" : "L"

            case "L", "l":
                guard let x = scanner.readNumber(), let y = scanner.readNumber() else { return }
                let target = activeCommand == "l"
                    ? CGPoint(x: current.x + x, y: current.y + y)
                    : CGPoint(x: x, y: y)
                path.addLine(to: target)
                current = target
                lastCubicControl = nil
                lastQuadControl = nil

            case "H", "h":
                guard let x = scanner.readNumber() else { return }
                let targetX = activeCommand == "h" ? current.x + x : x
                let target = CGPoint(x: targetX, y: current.y)
                path.addLine(to: target)
                current = target
                lastCubicControl = nil
                lastQuadControl = nil

            case "V", "v":
                guard let y = scanner.readNumber() else { return }
                let targetY = activeCommand == "v" ? current.y + y : y
                let target = CGPoint(x: current.x, y: targetY)
                path.addLine(to: target)
                current = target
                lastCubicControl = nil
                lastQuadControl = nil

            case "C", "c":
                guard let x1 = scanner.readNumber(), let y1 = scanner.readNumber(),
                      let x2 = scanner.readNumber(), let y2 = scanner.readNumber(),
                      let x = scanner.readNumber(), let y = scanner.readNumber() else { return }
                let isRel = activeCommand == "c"
                let cp1 = isRel ? CGPoint(x: current.x + x1, y: current.y + y1) : CGPoint(x: x1, y: y1)
                let cp2 = isRel ? CGPoint(x: current.x + x2, y: current.y + y2) : CGPoint(x: x2, y: y2)
                let end = isRel ? CGPoint(x: current.x + x, y: current.y + y) : CGPoint(x: x, y: y)
                path.addCurve(to: end, control1: cp1, control2: cp2)
                current = end
                lastCubicControl = cp2
                lastQuadControl = nil

            case "S", "s":
                guard let x2 = scanner.readNumber(), let y2 = scanner.readNumber(),
                      let x = scanner.readNumber(), let y = scanner.readNumber() else { return }
                let isRel = activeCommand == "s"
                let cp1: CGPoint
                if let prev = lastCubicControl {
                    cp1 = CGPoint(x: 2 * current.x - prev.x, y: 2 * current.y - prev.y)
                } else {
                    cp1 = current
                }
                let cp2 = isRel ? CGPoint(x: current.x + x2, y: current.y + y2) : CGPoint(x: x2, y: y2)
                let end = isRel ? CGPoint(x: current.x + x, y: current.y + y) : CGPoint(x: x, y: y)
                path.addCurve(to: end, control1: cp1, control2: cp2)
                current = end
                lastCubicControl = cp2
                lastQuadControl = nil

            case "Q", "q":
                guard let x1 = scanner.readNumber(), let y1 = scanner.readNumber(),
                      let x = scanner.readNumber(), let y = scanner.readNumber() else { return }
                let isRel = activeCommand == "q"
                let cp = isRel ? CGPoint(x: current.x + x1, y: current.y + y1) : CGPoint(x: x1, y: y1)
                let end = isRel ? CGPoint(x: current.x + x, y: current.y + y) : CGPoint(x: x, y: y)
                path.addQuadCurve(to: end, control: cp)
                current = end
                lastQuadControl = cp
                lastCubicControl = nil

            case "T", "t":
                guard let x = scanner.readNumber(), let y = scanner.readNumber() else { return }
                let isRel = activeCommand == "t"
                let cp: CGPoint
                if let prev = lastQuadControl {
                    cp = CGPoint(x: 2 * current.x - prev.x, y: 2 * current.y - prev.y)
                } else {
                    cp = current
                }
                let end = isRel ? CGPoint(x: current.x + x, y: current.y + y) : CGPoint(x: x, y: y)
                path.addQuadCurve(to: end, control: cp)
                current = end
                lastQuadControl = cp
                lastCubicControl = nil

            case "A", "a":
                guard let rx = scanner.readNumber(),
                      let ry = scanner.readNumber(),
                      let rotation = scanner.readNumber(),
                      let largeArc = scanner.readFlag(),
                      let sweep = scanner.readFlag(),
                      let x = scanner.readNumber(),
                      let y = scanner.readNumber() else { return }
                let end = activeCommand == "a"
                    ? CGPoint(x: current.x + x, y: current.y + y)
                    : CGPoint(x: x, y: y)
                addSVGArc(
                    to: &path,
                    from: current,
                    to: end,
                    rx: rx,
                    ry: ry,
                    xAxisRotationDegrees: rotation,
                    largeArc: largeArc,
                    sweep: sweep
                )
                current = end
                lastCubicControl = nil
                lastQuadControl = nil

            case "Z", "z":
                path.closeSubpath()
                current = subpathStart
                lastCubicControl = nil
                lastQuadControl = nil
                command = nil

            default:
                return
            }
        }
    }

    /// W3C SVG 1.1 F.6.5 / F.6.6 精确椭圆弧转分段三次贝塞尔曲线。
    private static func addSVGArc(
        to path: inout Path,
        from p1: CGPoint,
        to p2: CGPoint,
        rx rawRx: CGFloat,
        ry rawRy: CGFloat,
        xAxisRotationDegrees: CGFloat,
        largeArc: Bool,
        sweep: Bool
    ) {
        let x1 = Double(p1.x), y1 = Double(p1.y)
        let x2 = Double(p2.x), y2 = Double(p2.y)
        if abs(x1 - x2) < 1e-9 && abs(y1 - y2) < 1e-9 { return }

        var rx = abs(Double(rawRx))
        var ry = abs(Double(rawRy))
        if rx < 1e-9 || ry < 1e-9 {
            path.addLine(to: p2)
            return
        }

        let phi = Double(xAxisRotationDegrees) * .pi / 180.0
        let cosPhi = cos(phi)
        let sinPhi = sin(phi)

        let dx2 = (x1 - x2) * 0.5
        let dy2 = (y1 - y2) * 0.5
        let x1p = cosPhi * dx2 + sinPhi * dy2
        let y1p = -sinPhi * dx2 + cosPhi * dy2

        var rxSq = rx * rx
        var rySq = ry * ry
        let x1pSq = x1p * x1p
        let y1pSq = y1p * y1p

        let lambda = x1pSq / rxSq + y1pSq / rySq
        if lambda > 1.0 {
            let scale = sqrt(lambda)
            rx *= scale
            ry *= scale
            rxSq = rx * rx
            rySq = ry * ry
        }

        let sign: Double = (largeArc == sweep) ? -1.0 : 1.0
        let denom = rxSq * y1pSq + rySq * x1pSq
        let numer = max(0.0, rxSq * rySq - rxSq * y1pSq - rySq * x1pSq)
        let coef = sign * sqrt(denom > 0 ? numer / denom : 0.0)
        let cxp = coef * (rx * y1p / ry)
        let cyp = coef * (-(ry * x1p / rx))

        let cx = cosPhi * cxp - sinPhi * cyp + (x1 + x2) * 0.5
        let cy = sinPhi * cxp + cosPhi * cyp + (y1 + y2) * 0.5

        func vectorAngle(_ ux: Double, _ uy: Double, _ vx: Double, _ vy: Double) -> Double {
            let dot = ux * vx + uy * vy
            let mag = sqrt((ux * ux + uy * uy) * (vx * vx + vy * vy))
            let cosVal = mag > 0 ? min(max(dot / mag, -1.0), 1.0) : 1.0
            let cross = ux * vy - uy * vx
            return (cross < 0 ? -1.0 : 1.0) * acos(cosVal)
        }

        let ux = (x1p - cxp) / rx
        let uy = (y1p - cyp) / ry
        let vx = (-x1p - cxp) / rx
        let vy = (-y1p - cyp) / ry

        let theta1 = vectorAngle(1.0, 0.0, ux, uy)
        var dTheta = vectorAngle(ux, uy, vx, vy)
        if !sweep && dTheta > 0 {
            dTheta -= 2.0 * .pi
        } else if sweep && dTheta < 0 {
            dTheta += 2.0 * .pi
        }

        let segmentCount = max(1, Int(ceil(abs(dTheta) / (.pi * 0.5))))
        let delta = dTheta / Double(segmentCount)
        let alpha = (4.0 / 3.0) * tan(delta * 0.25)

        func mapPoint(_ px: Double, _ py: Double) -> CGPoint {
            let ex = rx * px
            let ey = ry * py
            return CGPoint(
                x: cx + cosPhi * ex - sinPhi * ey,
                y: cy + sinPhi * ex + cosPhi * ey
            )
        }

        for i in 0..<segmentCount {
            let t1 = theta1 + Double(i) * delta
            let t2 = t1 + delta
            let cos1 = cos(t1), sin1 = sin(t1)
            let cos2 = cos(t2), sin2 = sin(t2)

            let cp1 = mapPoint(cos1 - alpha * sin1, sin1 + alpha * cos1)
            let cp2 = mapPoint(cos2 + alpha * sin2, sin2 - alpha * cos2)
            let endPt = mapPoint(cos2, sin2)
            path.addCurve(to: endPt, control1: cp1, control2: cp2)
        }
    }

    private struct SVGScanner {
        private let chars: [Character]
        private var index: Int = 0

        init(_ string: String) {
            self.chars = Array(string)
        }

        var isAtEnd: Bool { index >= chars.count }

        func peek() -> Character? {
            index < chars.count ? chars[index] : nil
        }

        mutating func advance() {
            if index < chars.count { index += 1 }
        }

        mutating func skipSeparators() {
            while index < chars.count {
                let c = chars[index]
                if c == " " || c == "," || c == "\t" || c == "\n" || c == "\r" {
                    index += 1
                } else {
                    break
                }
            }
        }

        mutating func readFlag() -> Bool? {
            skipSeparators()
            guard let ch = peek(), ch == "0" || ch == "1" else { return nil }
            advance()
            return ch == "1"
        }

        mutating func readNumber() -> CGFloat? {
            skipSeparators()
            guard !isAtEnd else { return nil }

            let start = index
            if let ch = peek(), ch == "+" || ch == "-" {
                advance()
            }

            var hasDigit = false
            while let ch = peek(), ch.isNumber {
                hasDigit = true
                advance()
            }

            if let ch = peek(), ch == "." {
                advance()
                while let d = peek(), d.isNumber {
                    hasDigit = true
                    advance()
                }
            }

            if hasDigit, let ch = peek(), ch == "e" || ch == "E" {
                let expPos = index
                advance()
                if let sign = peek(), sign == "+" || sign == "-" {
                    advance()
                }
                var hasExpDigit = false
                while let d = peek(), d.isNumber {
                    hasExpDigit = true
                    advance()
                }
                if !hasExpDigit {
                    index = expPos
                }
            }

            guard hasDigit else {
                index = start
                return nil
            }
            let slice = String(chars[start..<index])
            return Double(slice).map { CGFloat($0) }
        }
    }
}

// MARK: - SwiftUI Shape & 图标组件

/// 24×24 等比缩放的原生矢量图标 `Shape`。
public struct InkBridgeVectorShape: Shape {
    public let name: InkBridgeIconName

    public init(name: InkBridgeIconName) {
        self.name = name
    }

    public func path(in rect: CGRect) -> Path {
        let base = InkBridgeSVGPathParser.unitPath(for: name)
        let scale = min(rect.width, rect.height) / 24.0
        let dx = rect.minX + (rect.width - 24.0 * scale) * 0.5
        let dy = rect.minY + (rect.height - 24.0 * scale) * 0.5
        let transform = CGAffineTransform(a: scale, b: 0, c: 0, d: scale, tx: dx, ty: dy)
        return base.applying(transform)
    }
}

/// 墨页原生线性矢量图标视图（统一 1.75pt 圆角描边，支持尺寸、颜色与实心星标态）。
public struct InkBridgeIcon: View {
    public let name: InkBridgeIconName
    public var size: CGFloat
    public var color: Color?
    public var strokeWidth: CGFloat
    public var filled: Bool

    public init(
        _ name: InkBridgeIconName,
        size: CGFloat = IBLayout.iconSize,
        color: Color? = nil,
        strokeWidth: CGFloat = IBLayout.strokeIcon,
        filled: Bool = false
    ) {
        self.name = name
        self.size = size
        self.color = color
        self.strokeWidth = strokeWidth
        self.filled = filled
    }

    public init(
        name: InkBridgeIconName,
        size: CGFloat = IBLayout.iconSize,
        color: Color? = nil,
        strokeWidth: CGFloat = IBLayout.strokeIcon,
        filled: Bool = false
    ) {
        self.init(name, size: size, color: color, strokeWidth: strokeWidth, filled: filled)
    }

    public var body: some View {
        let scaledStroke = strokeWidth * (size / 24.0)
        let shape = InkBridgeVectorShape(name: name)
        ZStack {
            if filled {
                if let color {
                    shape.fill(color)
                } else {
                    shape.fill(Color.primary)
                }
            }
            if let color {
                shape.stroke(
                    color,
                    style: StrokeStyle(lineWidth: scaledStroke, lineCap: .round, lineJoin: .round)
                )
            } else {
                shape.stroke(
                    style: StrokeStyle(lineWidth: scaledStroke, lineCap: .round, lineJoin: .round)
                )
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}
