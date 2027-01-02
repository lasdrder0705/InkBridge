import Foundation
import CoreGraphics

enum PaperTemplate: String, Codable, CaseIterable, Identifiable {
    case blank, standardRuled, narrowRuled, wideRuled, grid, dotted, cornell, mistakeLog, coordinate, music
    case engineering, isometric, checklist, penmanship, dayPlanner, weekPlanner, storyboard

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .blank: return "纯空白"
        case .standardRuled: return "标准横线"
        case .narrowRuled: return "窄横线"
        case .wideRuled: return "宽横线"
        case .grid: return "数学方格"
        case .dotted: return "点阵"
        case .cornell: return "康奈尔笔记"
        case .mistakeLog: return "错题本"
        case .coordinate: return "坐标纸"
        case .music: return "五线谱"
        case .engineering: return "工程方格"
        case .isometric: return "等轴网格"
        case .checklist: return "待办清单"
        case .penmanship: return "四线格"
        case .dayPlanner: return "日计划"
        case .weekPlanner: return "周计划"
        case .storyboard: return "分镜稿"
        }
    }

    var family: PaperFamily { PaperFamily.allCases.first { $0.templates.contains(self) } ?? .writing }
}

/// How paper is grouped wherever it's listed.
enum PaperFamily: String, CaseIterable, Identifiable {
    case writing, grids, planning, creative

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .writing: return "书写纸张"
        case .grids: return "网格与数学"
        case .planning: return "学习与计划"
        case .creative: return "创意与专题"
        }
    }

    var templates: [PaperTemplate] {
        switch self {
        case .writing: [.blank, .standardRuled, .narrowRuled, .wideRuled, .penmanship, .checklist]
        case .grids: [.grid, .dotted, .coordinate, .engineering, .isometric]
        case .planning: [.cornell, .mistakeLog, .dayPlanner, .weekPlanner]
        case .creative: [.music, .storyboard]
        }
    }
}

enum PaperColor: String, Codable, CaseIterable, Identifiable {
    case white, ivory, yellow, kraft, sage, blush, gray, charcoal, chalkboard

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .white: return "纯白"
        case .ivory: return "米黄护眼"
        case .yellow: return "淡黄便签"
        case .gray: return "浅雾灰"
        case .charcoal: return "深炭灰"
        case .kraft: return "牛皮纸"
        case .sage: return "豆沙绿"
        case .blush: return "浅樱粉"
        case .chalkboard: return "黑板绿"
        }
    }

    var rgb: (CGFloat, CGFloat, CGFloat) {
        switch self {
        case .white: (1, 1, 1)
        case .ivory: (0.992, 0.976, 0.925)
        case .yellow: (1, 0.973, 0.765)
        case .gray: (0.925, 0.929, 0.937)
        case .charcoal: (0.165, 0.169, 0.184)
        case .kraft: (0.851, 0.769, 0.627)
        case .sage: (0.867, 0.898, 0.843)
        case .blush: (0.965, 0.894, 0.878)
        case .chalkboard: (0.169, 0.243, 0.212)
        }
    }

    var isDark: Bool { self == .charcoal || self == .chalkboard }
}

enum PageSize: String, Codable, CaseIterable, Identifiable {
    case a4, a3, a5, b5, letter, ipad, widescreen

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .a4: return "A4（21.0 × 29.7 cm）"
        case .a3: return "A3（29.7 × 42.0 cm）"
        case .a5: return "A5（14.8 × 21.0 cm）"
        case .b5: return "B5（17.6 × 25.0 cm）"
        case .letter: return "美标 Letter"
        case .ipad: return "iPad 屏幕比例"
        case .widescreen: return "16:9 宽屏"
        }
    }

    var shortName: String {
        switch self {
        case .a4: return "A4"
        case .a3: return "A3"
        case .a5: return "A5"
        case .b5: return "B5"
        case .letter: return "Letter"
        case .ipad: return "iPad"
        case .widescreen: return "16:9"
        }
    }

    var points: CGSize {
        switch self {
        case .a4: CGSize(width: 595.28, height: 841.89)
        case .a3: CGSize(width: 841.89, height: 1190.55)
        case .a5: CGSize(width: 419.53, height: 595.28)
        case .b5: CGSize(width: 498.90, height: 708.66)
        case .letter: CGSize(width: 612, height: 792)
        case .ipad: CGSize(width: 768, height: 1024)
        case .widescreen: CGSize(width: 960, height: 540)
        }
    }

    /// 纸张对应的标准物理尺寸（厘米，宽 × 高）。
    var physicalSizeCM: CGSize {
        switch self {
        case .a4: CGSize(width: 21.0, height: 29.7)
        case .a3: CGSize(width: 29.7, height: 42.0)
        case .a5: CGSize(width: 14.8, height: 21.0)
        case .b5: CGSize(width: 17.6, height: 25.0)
        case .letter: CGSize(width: 21.59, height: 27.94)
        case .ipad: CGSize(width: 19.7, height: 26.27)
        case .widescreen: CGSize(width: 33.87, height: 19.05)
        }
    }

    /// 根据 PDF / 纸张页面尺寸（pt）自动识别 A4 / A3 / A5 / B5 / Letter 等标准规格（兼容竖版与横版），
    /// 返回角标名称与该页物理宽度（厘米），供精准厘米直尺实时换算刻度。
    static func detectStandardPaper(for pageSize: CGSize) -> (label: String, widthCM: CGFloat, heightCM: CGFloat) {
        let w = max(pageSize.width, 1)
        let h = max(pageSize.height, 1)
        let standards: [PageSize] = [.a4, .a3, .a5, .b5, .letter, .ipad, .widescreen]
        for candidate in standards {
            let pts = candidate.points
            let cm = candidate.physicalSizeCM
            // 竖版匹配（±4.5% 容差，兼容各类扫描 PDF 取整）
            if abs(w - pts.width) / pts.width <= 0.045 && abs(h - pts.height) / pts.height <= 0.045 {
                return (candidate.shortName, cm.width, cm.height)
            }
            // 横版匹配
            if abs(w - pts.height) / pts.height <= 0.045 && abs(h - pts.width) / pts.width <= 0.045 {
                return (candidate.shortName, cm.height, cm.width)
            }
        }
        // 标准 PostScript / PDF 定义：1 inch = 72 pt = 2.54 cm => 1 cm = 28.3464567 pt
        let ptPerCM: CGFloat = 72.0 / 2.54
        return ("页面", max(w / ptPerCM, 1.0), max(h / ptPerCM, 1.0))
    }
}
