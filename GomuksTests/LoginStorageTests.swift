import GomuksKit
import XCTest

/// These need the keychain of the app, as the one used by the unit tests of GomuksKit on macOS works differently.
final class LoginStorageTests: XCTestCase {
	private let storage = BackendStorage(.random())
	private var server: AuthServer!

	override func setUp() async throws {
		server = try await AuthServer()
	}

	override func tearDown() async throws {
		await storage.delete(keepingDevicePreferences: false)
	}

	private func login(_ username: String) -> Credentials {
		Credentials(server: server.url, username: username, password: "password")
	}

	private func connect() throws -> any BackendConnection {
		try XCTUnwrap(storage.connect(to: .remote(server: server.url)))
	}

	/// Changes the storage while a connection is waiting for a new token.
	private func authenticate(whileWaiting change: () async -> Void) async throws {
		await server.hold()
		let connection = try connect()
		let authentication = Task { try await connection.authenticate() }
		try await server.waitForHeldRequest()
		await change()
		await server.release()
		try await authentication.value
	}

	func testSavesNewTokens() async throws {
		storage.saveLogin(login("user"))
		let connection = try connect()
		try await connection.authenticate()
		XCTAssertEqual(storage.credentials.load()?.token, "token-1")
		try await connection.authenticate()
		XCTAssertEqual(storage.credentials.load()?.token, "token-2")
		// The app and its extensions have separate connections for the same login.
		try await connect().authenticate()
		XCTAssertEqual(storage.credentials.load()?.token, "token-3")
	}

	func testRemovedConnectionCannotRestoreLogin() async throws {
		storage.saveLogin(login("user"))
		try await authenticate { await storage.delete(keepingDevicePreferences: false) }
		XCTAssertNil(storage.credentials.load())
	}

	func testRemovedConnectionCannotOverwriteNewLogin() async throws {
		storage.saveLogin(login("old"))
		try await authenticate {
			await storage.delete(keepingDevicePreferences: false)
			storage.saveLogin(login("new"))
		}
		XCTAssertEqual(storage.credentials.load(), login("new"))
	}

	func testReplacedLoginIsNotOverwritten() async throws {
		storage.saveLogin(login("old"))
		try await authenticate { storage.saveLogin(login("new")) }
		XCTAssertEqual(storage.credentials.load(), login("new"))
	}

	func testMigratesLoginFromOldVersion() async throws {
		storage.credentials.save(login("user"))
		try await connect().authenticate()
		XCTAssertEqual(storage.credentials.load(), login("user"))

		storage.migrateLogin()
		let connection = try connect()
		storage.migrateLogin()
		try await connection.authenticate()
		XCTAssertEqual(storage.credentials.load()?.token, "token-2")
	}
}
