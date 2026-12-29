#if DEBUG
import XCTest
import SwiftUI
@testable import OwlLuna

@MainActor
final class AuthoringIntegrationTests: XCTestCase {
    func testNotebookAuthoringRoundTrip() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        var result: AuthoringProbeReport?
        let host = UIHostingController(rootView: AuthoringProbeView { result = $0 })
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil }
        for _ in 0..<1100 {
            if result != nil { break }
            try await Task.sleep(for: .milliseconds(70))
        }
        let report = try XCTUnwrap(result)
        XCTAssertNil(report.failure, report.failure ?? "")
        XCTAssertGreaterThanOrEqual(report.passed.count, 11, report.passed.joined(separator: "、"))
    }
}
#endif
