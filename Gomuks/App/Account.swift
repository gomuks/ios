import Foundation
import GomuksKit
import Observation

/// Owns the login credentials and the session created with them.
@MainActor @Observable
final class Account {
	private(set) var session: Session?

	init() {
		#if DEBUG
		if let credentials = Self.debugCredentials {
			session = Session(connection: Self.connect(credentials))
			return
		}
		#endif
		if let credentials = CredentialStore.load() {
			session = Session(connection: Self.connect(credentials))
		}
	}

	private static func connect(_ credentials: Credentials) -> BackendConnection {
		BackendConnection(credentials: credentials) { CredentialStore.save($0) }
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
		await session.destroy()
		CredentialStore.delete()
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
