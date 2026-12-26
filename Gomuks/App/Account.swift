import Foundation
import GomuksKit
import Observation

/// Owns the login credentials and the session created with them.
@MainActor @Observable
final class Account {
	private(set) var session: Session?
	let push = PushManager()

	init() {
		#if DEBUG
		// Unit tests run inside the app and shouldn't connect to a real backend.
		guard ProcessInfo.processInfo.environment["XCTestBundlePath"] == nil else {
			return
		}
		if let credentials = Self.debugCredentials {
			session = Session(connection: Self.connect(credentials))
			return
		}
		#endif
		if let credentials = KeychainItem.credentials.load() {
			session = Session(connection: Self.connect(credentials))
		}
	}

	private static func connect(_ credentials: Credentials) -> BackendConnection {
		BackendConnection(credentials: credentials) { KeychainItem.credentials.save($0) }
	}

	func logIn(server: URL, username: String, password: String) async throws {
		let credentials = Credentials(server: server, username: username, password: password)
		let connection = Self.connect(credentials)
		try await connection.authenticate()
		let session = Session(connection: connection)
		session.scenePhaseChanged(to: .active)
		self.session = session
	}

	func logOut() async {
		guard let session else {
			return
		}
		self.session = nil
		await push.deactivate(client: session.client)
		await session.destroy()
		KeychainItem.credentials.delete()
		await ShareSuggestions.clear()
	}

	/// Runs whenever the app has finished connecting to the backend.
	func connected() async {
		#if DEBUG
		// Permission prompts would get in the way of UI tests.
		guard Self.debugCredentials == nil else {
			return
		}
		#endif
		guard let session else {
			return
		}
		await push.activate(client: session.client)
	}

	#if DEBUG
	private static var debugCredentials: Credentials? {
		let environment = ProcessInfo.processInfo.environment
		guard let server = environment["GOMUKS_SERVER"].flatMap(Credentials.parseServer),
			let username = environment["GOMUKS_USERNAME"], let password = environment["GOMUKS_PASSWORD"]
		else {
			return nil
		}
		return Credentials(server: server, username: username, password: password)
	}
	#endif
}
