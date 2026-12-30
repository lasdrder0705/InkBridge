import InkBridgeKit

/// 仅在首次展示题面时播放。图元和标签先排版一次，回看与追问使用同一份完整几何。
struct LessonDiagramEntrance {
    let final: LessonPresentationSnapshot
    let duration: Double
    private let ranges: [Range<Double>]
    private let labelTimes: [Double]

    init(_ snapshot: LessonPresentationSnapshot) {
        final = snapshot
        var elapsed = 0.0
        var times = [Range<Double>]()
        for obj in snapshot.visibleObjects {
            let span: Double
            if obj.origin != .problem {
                span = 0
            } else {
                switch obj.kind {
                case .point, .text: span = 0.095
                case .circle, .ring: span = 0.56
                case .poly, .chain, .path, .rect: span = 0.48
                case .line, .arrow: span = 0.24
                default: span = 0.16
                }
            }
            times.append(elapsed..<(elapsed + span))
            elapsed += span
        }
        duration = min(2.8, elapsed)
        let scale = elapsed > 0 ? duration / elapsed : 0
        ranges = times.map { ($0.lowerBound * scale)..<($0.upperBound * scale) }
        labelTimes = snapshot.visibleVertexLabels.map { label in
            for (i, obj) in snapshot.visibleObjects.enumerated() where obj.origin == .problem {
                if obj.kind == .point, obj.geometry.points.first == label.vertex {
                    return times[i].upperBound * scale
                }
            }
            for (i, obj) in snapshot.visibleObjects.enumerated() where obj.origin == .problem {
                if let k = obj.geometry.points.firstIndex(of: label.vertex) {
                    return (k == 0 ? times[i].lowerBound : times[i].upperBound) * scale
                }
            }
            return elapsed * scale
        }
    }

    func frame(at elapsed: Double) -> LessonPresentationSnapshot {
        guard duration > 0, elapsed < duration else { return final }
        var frame = final
        // 题面条件依附在边角上，在题图轮廓到位后再显现，不能先悬空飘在白板上。
        let revealStart = duration * 0.86
        frame.activeSyncVisuals = frame.activeSyncVisuals.compactMap { visual in
            guard visual.zone == .zoneVisual && visual.op == .badgeTag else { return visual }
            guard elapsed > revealStart else { return nil }
            var visible = visual
            visible.opacity *= (elapsed - revealStart) / max(0.001, duration - revealStart)
            return visible
        }
        frame.visibleVertexLabels = zip(final.visibleVertexLabels, labelTimes).compactMap { label, time in
            elapsed >= time ? label : nil
        }
        frame.penTips.removeAll()
        for index in ranges.indices {
            let range = ranges[index]
            guard !range.isEmpty, elapsed < range.upperBound else { continue }
            var obj = final.visibleObjects[index]
            let fraction = max(0, (elapsed - range.lowerBound) / (range.upperBound - range.lowerBound))
            obj.visibleFraction = fraction
            obj.status = fraction > 0 ? .drawing : .queued
            if fraction > 0, obj.kind != .point, obj.kind != .text,
               let p = LessonVectorBoardGeometry.polylines(for: obj).first?.last {
                let tip = LessonPoint(x: p.x, y: p.y)
                obj.geometry.currentEnd = tip
                frame.penTips.append(.init(objectID: obj.objectID, position: tip, colorHex: obj.style.colorHex))
            }
            frame.visibleObjects[index] = obj
        }
        return frame
    }
}
