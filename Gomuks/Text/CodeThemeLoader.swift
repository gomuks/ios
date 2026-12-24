import GomuksKit
import Observation
import SwiftUI

@MainActor @Observable
final class CodeThemeLoader {
	private var themes: [String: CodeTheme] = [:]
	@ObservationIgnored private var requested: Set<String> = []
	private let connection: BackendConnection

	init(connection: BackendConnection) {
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
		let request = URLRequest(url: connection.url("codeblock/\(name).css"))
		guard let (data, response) = try? await connection.data(for: request), response.statusCode == 200 else {
			requested.remove(name)
			return
		}
		themes[name] = CodeTheme(css: String(decoding: data, as: UTF8.self))
	}
}
