import InkBridgeKit
import SwiftUI
import UIKit
import XCTest
@testable import OwlLuna

/// 回归防线：防止设置页单体 View 类型膨胀导致 Debug（`-Onone`）构建在 iPadOS 1MB 主线程栈上触发 `EXC_BAD_ACCESS` 栈溢出，
/// 并覆盖全部 7 个设置 Tab 与高级旧设置页在真实宿主 `UIHostingController` 中的布局渲染。
@MainActor
final class SettingsModalStabilityTests: XCTestCase {

    /// iPadOS 主线程栈仅 1 MB；Debug 模式下 `View.body` 的链式 modifier 会为 `Body` 分配多份栈临时缓冲。
    /// 将顶层设置页 `Body` 值类型严格控制在 4 KB 以内，可将峰值栈消耗压低至安全区间。
    private static let maxAllowedBodyBytes = 4096

    func testSettingsViewBodyMemoryFootprintIsBounded() {
        let measurements: [(String, Int, Int)] = [
            ("InkBridgeSettingsModalView", MemoryLayout<InkBridgeSettingsModalView>.size, MemoryLayout<InkBridgeSettingsModalView.Body>.size),
            ("AISettingsView", MemoryLayout<AISettingsView>.size, MemoryLayout<AISettingsView.Body>.size),
            ("AITeachingSettingsView", MemoryLayout<AITeachingSettingsView>.size, MemoryLayout<AITeachingSettingsView.Body>.size),
            ("LocalVoiceSettingsView", MemoryLayout<LocalVoiceSettingsView>.size, MemoryLayout<LocalVoiceSettingsView.Body>.size),
            ("PencilSettingsView", MemoryLayout<PencilSettingsView>.size, MemoryLayout<PencilSettingsView.Body>.size),
            ("OwlLunaSettingsView", MemoryLayout<OwlLunaSettingsView>.size, MemoryLayout<OwlLunaSettingsView.Body>.size),
        ]

        for (name, viewSize, bodySize) in measurements {
            print("[SettingsLayoutMetric] \(name): struct=\(viewSize) B, Body=\(bodySize) B")
            XCTAssertLessThan(
                bodySize,
                Self.maxAllowedBodyBytes,
                "\(name).Body 过大（\(bodySize) 字节，struct=\(viewSize) 字节），iPadOS Debug 构建极易在 1 MB 主线程栈上发生栈溢出，请将大段子区块拆分为独立 View struct。"
            )
        }
    }

    func testAllSettingsTabsRenderInHostingControllerWithoutCrash() {
        let windowScene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        let tempWindow: UIWindow? = windowScene.map { UIWindow(windowScene: $0) }
        tempWindow?.frame = CGRect(x: 0, y: 0, width: 960, height: 720)

        defer {
            tempWindow?.isHidden = true
            tempWindow?.rootViewController = nil
        }

        for tab in InkBridgeSettingsModalView.SectionTab.allCases {
            let root = InkBridgeSettingsModalView(initialTab: tab)
                .appModels()
            let host = UIHostingController(rootView: root)
            if let tempWindow {
                tempWindow.rootViewController = host
                tempWindow.isHidden = false
            }
            host.view.frame = CGRect(x: 0, y: 0, width: 960, height: 720)
            let fitted = host.sizeThatFits(in: CGSize(width: 960, height: 720))
            host.view.setNeedsLayout()
            host.view.layoutIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.03))
            XCTAssertGreaterThan(host.view.bounds.width, 0, "Tab \(tab.rawValue) 渲染后尺寸应有效")
            XCTAssertGreaterThan(fitted.height, 0, "Tab \(tab.rawValue) 拟合高度应有效")
        }
    }

    func testLegacyOwlLunaSettingsViewRendersWithAppModelsWithoutCrash() {
        let root = OwlLunaSettingsView().appModels()
        let host = UIHostingController(rootView: root)
        host.view.frame = CGRect(x: 0, y: 0, width: 820, height: 700)
        let fitted = host.sizeThatFits(in: CGSize(width: 820, height: 700))
        host.view.setNeedsLayout()
        host.view.layoutIfNeeded()
        XCTAssertGreaterThan(host.view.bounds.height, 0)
        XCTAssertGreaterThan(fitted.height, 0)
    }
}
