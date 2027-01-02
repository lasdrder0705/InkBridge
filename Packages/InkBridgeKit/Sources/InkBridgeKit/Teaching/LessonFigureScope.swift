import Foundation

/// 同一题纸可能把点 A 同时印在几幅图里。仅在检测到成组重名和图号时启用，
/// 不把单图上的 F₁、F₂ 或单独添加的辅助点误判为两幅图。
struct LessonFigureScope {
    private static let markers = try! NSRegularExpression(
        pattern: #"(?:图\s*[\(（]?([一二三四五六七八九1-9])[\)）]?|第\s*([一二三四五六七八九1-9])\s*(?:小)?问)"#)

    private static func numbers(in text: String, switching: Bool) -> [Int] {
        let ns = text as NSString
        return markers.matches(in: text, range: NSRange(location: 0, length: ns.length)).compactMap { match in
            if switching {
                let start = match.range.location
                let before = ns.substring(with: NSRange(location: max(0, start - 6), length: min(start, 6)))
                    .trimmingCharacters(in: .whitespaces)
                // “由第一问可知”引用前面的结论，并没有把讲解切回图 1。
                if ["由", "根据", "利用", "沿用", "借助", "结合", "上一问", "对比"].contains(where: before.hasSuffix) {
                    return nil
                }
            }
            let value = ns.substring(with: match.range(at: match.range(at: 1).location == NSNotFound ? 2 : 1))
            return Int(value) ?? Array("零一二三四五六七八九").firstIndex(where: { String($0) == value })
        }
    }

    let groups: [Int: [String: String]]
    let active: Int

    init(state: LessonState, step: LessonStep, points: [String: LessonPoint]) {
        guard state.source.photoLayout == .vectorBoard, points.count >= 4 else {
            groups = [:]; active = 1; return
        }
        let captions = state.objects.values.compactMap { $0.kind == .text ? $0.geometry.text : nil }
        let ids = Set(Self.numbers(in: ([state.problemText] + captions).joined(separator: "\n"), switching: false))
        guard ids.count > 1 else { groups = [:]; active = 1; return }
        var aliases: [Int: [String: String]] = [:]
        for name in points.keys where name.count == 1 && name.first?.isUppercase == true {
            for number in ids where number > 1 {
                let qualified = name + String(number)
                if points[qualified] != nil {
                    aliases[1, default: [:]][name] = name
                    aliases[number, default: [:]][name] = qualified
                }
            }
        }
        let available = aliases.filter { $0.value.count >= 2 }
        guard available.count > 1 else { groups = [:]; active = 1; return }
        groups = available
        let previous = state.plan.steps.prefix(while: { $0.stepID != step.stepID })
        for beat in [step] + previous.reversed() {
            let scopes = Self.numbers(in: beat.say + " " + beat.line, switching: true)
            if let number = scopes.last(where: { available[$0] != nil }) { active = number; return }
        }
        active = 1
    }

    func resolve(_ name: String, in override: Int? = nil) -> String {
        groups[override ?? active]?[name] ?? name
    }

    /// 新辅助线和中点等构造也要跟随所在小问。只转换已知同名顶点，显式坐标、图号和新点保留。
    func bindDrawing(_ step: inout LessonStep) {
        guard active > 1, var aliases = groups[active] else { return }
        for anchor in step.anchors { aliases[anchor.name] = nil }
        func point(_ expr: LessonPointExpr) -> LessonPointExpr {
            switch expr {
            case .named(let name): return .named(aliases[name] ?? name)
            case .coordinate: return expr
            case .mid(let a, let b): return .mid(point(a), point(b))
            case .foot(let p, let a, let b): return .foot(point: point(p), lineA: point(a), lineB: point(b))
            case .cross(let a, let b, let p, let q): return .cross(p1: point(a), p2: point(b), p3: point(p), p4: point(q))
            case .offset(let p, let x, let y): return .offset(point(p), dx: x, dy: y)
            case .along(let a, let b, let t): return .along(point(a), point(b), t: t)
            case .perp(let a, let b, let d): return .perp(point(a), point(b), distance: d)
            }
        }
        func bound(_ op: LessonDrawOp) -> LessonDrawOp {
            switch op {
            case let .define(n, p): return .define(name: n, expr: point(p))
            case let .point(n, p, c, x, y): return .point(name: n, at: point(p), color: c, dx: x, dy: y)
            case let .line(a, b, c, d): return .line(from: point(a), to: point(b), color: c, dashed: d)
            case let .arrow(a, b, c, d): return .arrow(from: point(a), to: point(b), color: c, dashed: d)
            case let .poly(p, c, d): return .poly(points: p.map(point), color: c, dashed: d)
            case let .chain(p, c, d): return .chain(points: p.map(point), color: c, dashed: d)
            case let .rightAngle(a, v, b, c, s): return .rightAngle(p: point(a), vertex: point(v), q: point(b), color: c, size: s)
            case let .circle(p, r, c, d):
                let radius: LessonCircleRadius
                if case let .through(a) = r { radius = .through(point(a)) } else { radius = r }
                return .circle(center: point(p), radius: radius, color: c, dashed: d)
            case let .arc(p, r, a, b, c, d): return .arc(center: point(p), radius: r, startDeg: a, endDeg: b, color: c, dashed: d)
            case let .ring(p, x, y, c, d): return .ring(center: point(p), rx: x, ry: y, color: c, dashed: d)
            case let .rect(p, w, h, c, d): return .rect(origin: point(p), width: w, height: h, color: c, dashed: d)
            case let .text(p, t, c, s): return .text(at: point(p), text: t, color: c, size: s)
            default: return op
            }
        }
        for i in step.ops.indices {
            let op = bound(step.ops[i].op)
            if op != step.ops[i].op { step.ops[i].op = op; step.assignedVertices = [] }
        }
    }
}

extension LessonActiveSyncVisual {
    /// 同一条边的变量解出数值后，直接替换旧值。不能用步号合并不同图的同名边。
    static func merge(_ visual: Self, into list: inout [Self]) {
        if let existing = list.firstIndex(where: { prior in
            if prior.id == visual.id { return true }
            guard visual.zone == .zoneVisual, prior.zone == .zoneVisual,
                  prior.op == .badgeTag, visual.op == .badgeTag, !visual.points.isEmpty else { return false }
            if prior.contentText?.hasPrefix("周长=") != visual.contentText?.hasPrefix("周长=") { return false }
            if prior.points.count == 3, visual.points.count == 3 {
                return (prior.points[1] == visual.points[1] && prior.points[2] == visual.points[2]) ||
                    (prior.points[1] == visual.points[2] && prior.points[2] == visual.points[1])
            }
            if let a = LessonAngleMark(prior), let b = LessonAngleMark(visual) { return a.coincides(with: b) }
            return prior.points.first == visual.points.first &&
                (prior.targetText == visual.targetText || prior.contentText == visual.contentText)
        }) {
            // 只有弧线而没有数值的动作不能擦掉已经讲出的答案。
            if visual.op == .badgeTag, visual.contentText?.isEmpty != false,
               list[existing].contentText?.isEmpty == false { return }
            // 例如先写出 b=8、a=10，稍后推导用 b、a=5k 代称，不让代号抹去已知数值。
            if visual.op == .badgeTag, let old = list[existing].contentText, let new = visual.contentText,
               old != new, old.contains(where: \.isNumber) {
                func usesVariable(_ value: String) -> Bool {
                    let rhs = value.split(separator: "=").last ?? Substring(value)
                    return rhs.contains { $0.isASCII && $0.isLetter } &&
                        !["cm", "mm", "dm", "km", "rad"].contains(where: rhs.hasSuffix)
                }
                if !usesVariable(old) && usesVariable(new) { return }
            }
            list[existing] = visual
        } else {
            list.append(visual)
        }
    }
}
