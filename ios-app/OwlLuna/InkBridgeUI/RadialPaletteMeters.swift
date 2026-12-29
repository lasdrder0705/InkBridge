import SwiftUI
import InkBridgeKit

/// The track and the number sit on opposite sides of the contact at the centre.
struct IBRadialWidthMeter: View {
    let width: Double
    let color: InkColor

    var body: some View {
        let travel = IBRadialTarget.widthTravel
        let filled = PencilStrokeWidthMetrics.sliderValue(forWidth: CGFloat(width)) * travel
        let previewHeight = max(1, CGFloat(width))
        return ZStack {
            Circle().fill(IBColor.glassStrong)
            ZStack {
                Capsule().fill(IBColor.textTertiary.opacity(0.35))
                    .frame(width: 7, height: travel + 7)
                Capsule().fill(IBColor.accent)
                    .frame(width: 7, height: filled + 7)
                    .offset(y: (travel - filled) / 2)
                ForEach(0..<7, id: \.self) { i in
                    Capsule().fill(IBColor.textTertiary.opacity(0.65))
                        .frame(width: i % 3 == 0 ? 8 : 4, height: 1.5)
                        .offset(x: -13, y: travel / 2 - CGFloat(i) * travel / 6)
                }
                Circle().fill(.white)
                    .frame(width: 21, height: 21)
                    .overlay(Circle().strokeBorder(IBColor.accent, lineWidth: 3))
                    .shadow(color: .black.opacity(0.16), radius: 3, y: 1)
                    .offset(y: travel / 2 - filled)
            }
            .offset(x: -40)
            VStack(spacing: 6) {
                Text("笔宽").font(.system(size: 12, weight: .medium)).foregroundStyle(IBColor.textSecondary)
                Text(String(format: "%.1f pt", width))
                    .font(.system(size: 19, weight: .semibold, design: .rounded).monospacedDigit())
                    .foregroundStyle(IBColor.textPrimary)
                    .lineLimit(1).minimumScaleFactor(0.8)
                Capsule().fill(color.swiftUIColor)
                    .overlay(Capsule().strokeBorder(IBColor.textSecondary.opacity(0.25), lineWidth: 0.5))
                    .frame(width: 56, height: previewHeight)
                    .frame(height: 38)
            }
            .frame(width: 78)
            .offset(x: 38)
        }
        .accessibilityHidden(true)
    }
}

struct IBRadialHistoryMeter: View {
    let dial: IBHistoryDial

    private var caption: String {
        if let limit = dial.limit { return limit == .undo ? "已到最早" : "已是最新" }
        if dial.position == 0 { return dial.lastDirection == nil ? "沿圆盘滑动" : "回到起点" }
        return dial.position < 0 ? "已撤销" : "已重做"
    }

    var body: some View {
        ZStack {
            Circle().fill(IBColor.glassStrong)
            Circle().strokeBorder(IBColor.lineStrong.opacity(0.7), lineWidth: 1).padding(30)
            ForEach(0..<24, id: \.self) { i in
                Capsule().fill(i % 3 == 0 ? IBColor.textSecondary : IBColor.textTertiary)
                    .frame(width: i % 3 == 0 ? 3 : 2, height: i % 3 == 0 ? 13 : 8)
                    .offset(y: -89)
                    .rotationEffect(.degrees(Double(i * 15)))
            }
            Circle().fill(IBColor.accent)
                .frame(width: 17, height: 17)
                .overlay(Circle().strokeBorder(.white, lineWidth: 2))
                .shadow(color: .black.opacity(0.12), radius: 2)
                .offset(x: 88 * cos(dial.angle), y: 88 * sin(dial.angle))
            VStack(spacing: 6) {
                Text(caption)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(IBColor.textSecondary)
                if dial.position != 0 {
                    Text("\(abs(dial.position)) 步")
                        .font(.system(size: 23, weight: .bold, design: .rounded).monospacedDigit())
                        .foregroundStyle(IBColor.textPrimary)
                }
                HStack(spacing: 14) {
                    hint("arrow.counterclockwise", "撤销", .undo)
                    hint("arrow.clockwise", "重做", .redo)
                }
            }
        }
        .accessibilityHidden(true)
    }

    private func hint(_ symbol: String, _ name: String, _ direction: IBHistoryDirection) -> some View {
        VStack(spacing: 3) {
            Image(systemName: symbol).font(.system(size: 17, weight: .semibold))
            Text(name).font(.system(size: 11, weight: .medium))
        }
        .foregroundStyle(dial.limit == direction ? IBColor.textDisabled :
                            dial.lastDirection == direction ? IBColor.accent : IBColor.textSecondary)
    }
}
