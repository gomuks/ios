import GomuksKit
import SwiftUI
import XCTest

@testable import Gomuks

@MainActor
final class WindowTintTests: XCTestCase {
	/// The share sheet resolves the tint while encoding its configuration on a background queue.
	func testResolvingTintInBackground() async throws {
		let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
		let window = UIWindow(windowScene: scene)
		window.rootViewController = UIHostingController(rootView: WindowTint(colors: ThemeColors()))
		window.isHidden = false
		defer { window.isHidden = true }
		window.layoutIfNeeded()

		let tint = try XCTUnwrap(window.tintColor)
		let resolved = await Task.detached {
			tint.resolvedColor(with: UITraitCollection(userInterfaceStyle: .dark))
		}.value
		XCTAssertEqual(resolved, UIColor(rgb: ThemeColors.defaultAccent.dark.value))
	}
}
