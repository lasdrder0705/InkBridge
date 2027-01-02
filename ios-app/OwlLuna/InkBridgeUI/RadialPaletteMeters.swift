import SwiftUI
import InkBridgeKit

// MARK: - Apple 备忘录风格深色双圈笔宽刻度盘

/// The track and the number sit on opposite sides of the contact at the centre.
struct IBRadialWidthMeter: View {
    let width: Double
    let color: InkColor

    var body: some View {
        let travel = IBRadialTarget.widthTravel
        let progress = PencilStrokeWidthMetrics.sliderValue(forWidth: CGFloat(width))
        let filled = progress * travel
        let previewHeight = max(1.5, min(CGFloat(width), 34))

        return ZStack {
            // 深色烟熏圆盘 + 双圈精密白描边
            Circle()
                .fill(IBRadialSmokedPalette.shellFill.opacity(0.95))
            Circle()
                .strokeBorder(Color.white.opacity(0.84), lineWidth: 1.25)
            Circle()
                .strokeBorder(Color.white.opacity(0.16), lineWidth: 0.85)
                .padding(10)

            // 左侧精密竖向刻度条 + 滑块珠
            ZStack {
                Capsule()
                    .fill(Color.white.opacity(0.16))
                    .frame(width: 6, height: travel + 6)
                Capsule()
                    .fill(
                        LinearGradient(
                            colors: [Color.white.opacity(0.92), IBColor.accent],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
                    .frame(width: 6, height: filled + 6)
                    .offset(y: (travel - filled) / 2)

                ForEach(0..<13, id: \.self) { i in
                    let isMajor = i % 3 == 0
                    Capsule()
                        .fill(Color.white.opacity(isMajor ? 0.78 : 0.34))
                        .frame(width: isMajor ? 9 : 4.5, height: isMajor ? 1.6 : 1.1)
                        .offset(x: -13, y: travel / 2 - CGFloat(i) * travel / 12)
                }

                // 精密滑块珠
                Circle()
                    .fill(IBRadialSmokedPalette.innerHubFill)
                    .frame(width: 22, height: 22)
                    .overlay(Circle().strokeBorder(Color.white.opacity(0.92), lineWidth: 2.2))
                    .overlay(
                        Circle()
                            .fill(color.swiftUIColor)
                            .frame(width: 8, height: 8)
                    )
                    .shadow(color: .black.opacity(0.45), radius: 4, y: 1.5)
                    .offset(y: travel / 2 - filled)
            }
            .offset(x: -40)

            // 右侧数值与真实粗细预览
            VStack(spacing: 7) {
                Text("笔宽")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(IBRadialSmokedPalette.secondaryGlyph)

                Text(String(format: "%.1f pt", width))
                    .font(.system(size: 19, weight: .semibold, design: .rounded).monospacedDigit())
                    .foregroundStyle(IBRadialSmokedPalette.primaryGlyph)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)

                ZStack {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(Color.white.opacity(0.08))
                        .overlay(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .strokeBorder(Color.white.opacity(0.14), lineWidth: 0.75)
                        )
                    Capsule()
                        .fill(color.swiftUIColor)
                        .overlay(Capsule().strokeBorder(Color.white.opacity(0.45), lineWidth: 0.7))
                        .frame(width: 56, height: previewHeight)
                }
                .frame(width: 68, height: 42)
            }
            .frame(width: 78)
            .offset(x: 38)
        }
        .accessibilityHidden(true)
    }
}

// MARK: - Apple 备忘录风格深色双圈放射刻度撤销/重做转盘（1:1 对标 57ee6ba5.jpg）

struct IBRadialHistoryMeter: View {
    let dial: IBHistoryDial

    private var caption: String {
        if let limit = dial.limit { return limit == .undo ? "已到最早" : "已是最新" }
        if dial.position == 0 { return dial.lastDirection == nil ? "沿圆盘滑动" : "回到起点" }
        return dial.position < 0 ? "已撤销" : "已重做"
    }

    /// 计算每根放射刻度相对当前滑块珠角度的明暗层次，呈现 Apple 备忘录的动态光感。
    private func tickOpacity(forIndex index: Int) -> Double {
        let tickAngle = Double(index) * (.pi / 12.0) - .pi * 0.5
        let diff = abs(atan2(sin(tickAngle - Double(dial.angle)), cos(tickAngle - Double(dial.angle))))
        if diff < 0.28 { return 0.96 }
        if diff < 1.10 { return 0.78 }
        if diff < 2.20 { return 0.52 }
        return 0.26
    }

    var body: some View {
        let trackRadius: CGFloat = 87

        return ZStack {
            // 深色烟熏环形表盘外底
            Circle()
                .fill(IBRadialSmokedPalette.shellFill.opacity(0.95))

            // 内圈深黑透明空洞质感（复刻双圈刻度盘视觉焦点）
            Circle()
                .fill(IBRadialSmokedPalette.innerHubFill.opacity(0.96))
                .padding(34)

            // 精密双层白色极细同心圆描边（外圈 + 内圈）
            Circle()
                .strokeBorder(Color.white.opacity(0.88), lineWidth: 1.3)
            Circle()
                .strokeBorder(Color.white.opacity(0.82), lineWidth: 1.15)
                .padding(34)

            // 24 根放射状精密刻度线（每 15° 一格）
            ForEach(0..<24, id: \.self) { i in
                let isQuarter = i % 6 == 0
                Capsule()
                    .fill(Color.white.opacity(tickOpacity(forIndex: i)))
                    .frame(width: isQuarter ? 2.1 : 1.7, height: isQuarter ? 13 : 10.5)
                    .offset(y: -trackRadius)
                    .rotationEffect(.degrees(Double(i * 15)))
            }

            // 沿环形轨道移动的深色圆形滑块珠（内置撤销/重做矢量图标）
            ZStack {
                Circle()
                    .fill(Color(red: 0.09, green: 0.095, blue: 0.11))
                    .frame(width: 26, height: 26)
                    .overlay(
                        Circle()
                            .strokeBorder(Color.white.opacity(0.32), lineWidth: 1.0)
                    )
                    .shadow(color: Color.black.opacity(0.55), radius: 4, y: 1.5)

                InkBridgeIcon(
                    dial.lastDirection == .redo ? .redo : .undo,
                    size: 13.5,
                    color: Color.white.opacity(0.95),
                    strokeWidth: 2.1
                )
            }
            .offset(x: trackRadius * cos(dial.angle), y: trackRadius * sin(dial.angle))

            // 中心状态读数
            VStack(spacing: 5) {
                Text(caption)
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(IBRadialSmokedPalette.secondaryGlyph)

                if dial.position != 0 {
                    Text("\(abs(dial.position)) 步")
                        .font(.system(size: 22, weight: .bold, design: .rounded).monospacedDigit())
                        .foregroundStyle(IBRadialSmokedPalette.primaryGlyph)
                }

                HStack(spacing: 14) {
                    hint(.undo, "撤销", .undo)
                    hint(.redo, "重做", .redo)
                }
            }
        }
        .accessibilityHidden(true)
    }

    private func hint(_ icon: InkBridgeIconName, _ name: String, _ direction: IBHistoryDirection) -> some View {
        let isDisabled = dial.limit == direction
        let isActive = dial.lastDirection == direction
        let tint: Color = isDisabled
            ? Color.white.opacity(0.24)
            : (isActive ? Color.white : Color.white.opacity(0.62))

        return VStack(spacing: 3) {
            InkBridgeIcon(icon, size: 15, color: tint, strokeWidth: 2.0)
            Text(name)
                .font(.system(size: 10.5, weight: isActive ? .semibold : .medium))
                .foregroundStyle(tint)
        }
    }
}
