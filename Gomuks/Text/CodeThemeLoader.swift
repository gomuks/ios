import GomuksKit
import Observation
import SwiftUI

@MainActor @Observable
final class CodeThemeLoader {
	private var themes: [String: CodeTheme] = [:]
	@ObservationIgnored private var requested: Set<String> = []
	private let connection: any BackendConnection

	init(connection: any BackendConnection) {
		self.connection = connection
	}

	func theme(_ name: String, _ colorScheme: ColorScheme) -> CodeTheme? {
		let name = name == "auto" ? colorScheme == .dark ? "github-dark" : "github" : name
		if let theme = themes[name] {
			return theme
		}
		if requested.insert(name).inserted {
			Task { await load(name) }
		}
		return nil
	}

	private func load(_ name: String) async {
		guard let css = try? await connection.codeTheme(name) else {
			requested.remove(name)
			return
		}
		themes[name] = CodeTheme(css: css)
	}
}
