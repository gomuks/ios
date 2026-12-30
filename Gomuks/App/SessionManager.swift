import Foundation
import GomuksKit
import OSLog
import Observation
import SwiftUI

private let log = Logger(subsystem: "app.gomuks.ios", category: "sessions")

/// Owns the list of backends and the sessions of the ones that have been opened.
@MainActor @Observable
final class SessionManager {
	private(set) var backends: [BackendProfile] = []
	private(set) var sessions: [BackendID: Session] = [:]
	/// The session that's shown in the app.
	private(set) var current: Session?
	private(set) var unreadCounts: [BackendID: Int] = [:]
	let push: PushManager

	@ObservationIgnored private let registry: BackendRegistry
	@ObservationIgnored private let defaults: UserDefaults
	@ObservationIgnored private let connect: (BackendProfile) -> (any BackendConnection)?
	@ObservationIgnored private let donations: DonationStore
	@ObservationIgnored private var observers: [BackendID: Task<Void, Never>] = [:]
	@ObservationIgnored private var removal: Task<Void, Never>?
	@ObservationIgnored private var isActive = false
	@ObservationIgnored var onSessionCreated: ((Session) -> Void)?
	/// Called before disconnecting from a backend that's being removed.
	@ObservationIgnored var onRemove: ((BackendID) async -> Void)?
	/// These stay connected even if the app is in the background.
	@ObservationIgnored var backendsWithCalls: Set<BackendID> = [] {
		didSet {
			if backendsWithCalls != oldValue {
				// Lazy backends don't have a session before they're opened.
				backendsWithCalls.forEach { _ = session(for: $0) }
				updateConnections()
			}
		}
	}

	private static let selectedKey = "selected_backend"
	private static let donationsHaveGroupsKey = "donations_have_groups"

	convenience init() {
		#if DEBUG
		// Unit tests run inside the app and shouldn't connect to a real backend.
		guard ProcessInfo.processInfo.environment["XCTestBundlePath"] == nil else {
			self.init(registry: BackendRegistry(name: "test-backends"))
			return
		}
		if let credentials = Self.debugCredentials {
			Self.replaceBackends(with: credentials)
		}
		#endif
		self.init(registry: BackendRegistry())
	}

	init(
		registry: BackendRegistry, defaults: UserDefaults = .standard, donations: DonationStore = .system,
		connect: @escaping (BackendProfile) -> (any BackendConnection)? = { BackendStorage($0.id).connect(to: $0.location) }
	) {
		self.registry = registry
		self.defaults = defaults
		self.donations = donations
		self.connect = connect
		push = PushManager(registry: registry)
		loadBackends()
	}

	private func loadBackends() {
		backends = registry.load()
		for backend in backends {
			BackendStorage(backend.id).migrateLogin()
		}
		loadUnreadCounts()
		for backend in backends where backend.connectionMode == .eager {
			_ = session(for: backend.id)
		}
		let selected = defaults.string(forKey: Self.selectedKey).map(BackendID.init(rawValue:))
		current = selected.flatMap(session) ?? firstSession
	}

	private var firstSession: Session? {
		backends.lazy.compactMap { self.session(for: $0.id) }.first
	}

	/// Returns the session of a backend, creating it without connecting if it hasn't been opened yet.
	func session(for id: BackendID) -> Session? {
		if let session = sessions[id] {
			return session
		}
		guard let backend = backend(id), let connection = connect(backend) else {
			return nil
		}
		let session = Session(connection: connection, storage: BackendStorage(id))
		sessions[id] = session
		observers[id] = Task { [weak self] in await self?.observe(session) }
		onSessionCreated?(session)
		return session
	}

	func backend(_ id: BackendID) -> BackendProfile? {
		backends.first { $0.id == id }
	}

	// MARK: Connecting

	func scenePhaseChanged(to phase: ScenePhase) {
		switch phase {
		case .active:
			isActive = true
			// The keychain can't be read if the system launches the app before the device has been unlocked.
			if backends.isEmpty {
				loadBackends()
			}
			// The notification service may have received pushes for backends that aren't connected.
			loadUnreadCounts()
		case .background:
			isActive = false
			for session in sessions.values where session.isConnected {
				ShareSuggestions.save(session)
			}
		default:
			return
		}
		updateConnections()
	}

	private func updateConnections() {
		for session in sessions.values {
			let isWanted = session === current || backend(session.id)?.connectionMode == .eager
			session.setConnected((isActive && isWanted) || backendsWithCalls.contains(session.id))
		}
	}

	func select(_ id: BackendID) {
		guard id != current?.id, let session = session(for: id) else {
			return
		}
		show(session)
	}

	private func show(_ session: Session?) {
		current?.panel = nil
		current?.audio.stop()
		current = session
		defaults.set(session?.id.rawValue, forKey: Self.selectedKey)
		updateConnections()
	}

	// MARK: Reacting to changes

	private struct Snapshot: Equatable {
		let isInitialized: Bool
		let unread: UnreadNotifications?
		let user: BackendProfile.User?

		@MainActor
		init(_ client: Client) {
			isInitialized = client.isInitialized
			unread = UnreadNotifications(client)
			user = client.state.flatMap { state in
				state.userID.isEmpty
					? nil : .init(id: state.userID, displayName: state.displayName, avatarURL: state.avatarURL)
			}
		}
	}

	private func observe(_ session: Session) async {
		var previous: Snapshot?
		for await snapshot in Observations({ @MainActor in Snapshot(session.client) }) {
			guard !Task.isCancelled else {
				return
			}
			if let user = snapshot.user, user != previous?.user {
				update(session.id) { $0.user = user }
				cacheAvatar(of: user, in: session)
			}
			if snapshot.isInitialized, previous?.isInitialized != true {
				ShareSuggestions.save(session)
				Task { await activatePush(session) }
			}
			if let unread = snapshot.unread, unread != previous?.unread {
				unreadCounts[session.id] = unread.count
				Task { await push.update(unread, for: session.id) }
			}
			previous = snapshot
		}
	}

	/// The list of backends also shows the avatars of the ones that aren't connected, but only from the disk cache.
	private func cacheAvatar(of user: BackendProfile.User, in session: Session) {
		guard let request = AvatarView(id: user.id, name: nil, url: user.avatarURL).request else {
			return
		}
		Task { try? await session.media.file(request.uri, isEncrypted: request.isEncrypted, isAvatar: request.isAvatar) }
	}

	private func activatePush(_ session: Session) async {
		#if DEBUG
		// Permission prompts would get in the way of UI tests.
		guard Self.debugCredentials == nil, ProcessInfo.processInfo.environment["XCTestBundlePath"] == nil else {
			return
		}
		#endif
		if backend(session.id)?.allowsNotifications == true {
			await push.activate(session.client)
		}
	}

	private func loadUnreadCounts() {
		for backend in backends {
			unreadCounts[backend.id] = BackendStorage(backend.id).unreadCount.load()
		}
	}

	func decryptPush(_ userInfo: [AnyHashable: Any]) throws -> (backend: BackendProfile, payload: PushPayload) {
		try registry.decryptPush(userInfo)
	}

	func handleBackgroundPush(_ userInfo: [AnyHashable: Any]) async throws {
		let (backend, payload) = try decryptPush(userInfo)
		await MessageNotification.removeDismissed(by: payload, from: backend.id)
		if let unreadCount = payload.unreadCount {
			unreadCounts[backend.id] = unreadCount
			await push.setUnreadCount(unreadCount, for: backend.id)
		}
	}

	/// Counts of backends with neither notifications nor a permanent connection are hidden, as they'd usually be outdated.
	func displayedUnreadCount(of backend: BackendProfile) -> Int? {
		backend.allowsNotifications || backend.connectionMode == .eager ? unreadCounts[backend.id] : nil
	}

	/// Whether any backend other than the current one has unread notifications.
	var hasUnreadElsewhere: Bool {
		backends.contains { $0.id != current?.id && $0.allowsNotifications && unreadCounts[$0.id, default: 0] > 0 }
	}

	// MARK: Changing backends

	func add(
		server: URL, username: String, password: String, connectionMode: BackendProfile.ConnectionMode = .eager,
		allowsNotifications: Bool = true
	) async throws {
		try checkDuplicates(server: server, username: username)
		let connection = RemoteConnection(
			credentials: Credentials(server: server, username: username, password: password)
		)
		try await connection.authenticate()
		let credentials = await connection.credentials
		await deleteLegacyDonations()
		// The new backend may use the same storage as a removed one. Nothing after this may suspend.
		await waitForRemovals()
		try checkDuplicates(server: server, username: username)
		let id = BackendRegistry.newID(existing: backends)
		BackendStorage(id).saveLogin(credentials)
		var backend = BackendProfile(id: id, location: .remote(server: server), connectionMode: connectionMode)
		backend.allowsNotifications = allowsNotifications
		add(backend)
	}

	private func checkDuplicates(server: URL, username: String) throws {
		for backend in backends {
			let existing = BackendStorage(backend.id).credentials.load()
			if existing?.server == server, existing?.username == username {
				throw DuplicateBackendError()
			}
		}
	}

	private func waitForRemovals() async {
		var finished: Task<Void, Never>?
		while let removal, removal != finished {
			await removal.value
			finished = removal
		}
	}

	/// Old versions didn't set the group of donations, so they can't be deleted separately after adding a second backend.
	private func deleteLegacyDonations() async {
		guard !defaults.bool(forKey: Self.donationsHaveGroupsKey), backends.allSatisfy({ $0.id == .original }) else {
			return
		}
		do {
			try await donations.deleteAll()
			defaults.set(true, forKey: Self.donationsHaveGroupsKey)
		} catch {
			log.error("Failed to delete old donations: \(error)")
		}
	}

	private func add(_ backend: BackendProfile) {
		backends.append(backend)
		registry.save(backends)
		select(backend.id)
	}

	/// Disconnects from a backend and forgets everything about it.
	func remove(_ id: BackendID) async {
		guard backend(id) != nil else {
			return
		}
		let session = session(for: id)
		session?.isRemoved = true
		observers.removeValue(forKey: id)?.cancel()
		sessions[id] = nil
		unreadCounts[id] = nil
		backends.removeAll { $0.id == id }
		registry.save(backends)
		if session === current {
			show(firstSession)
		}
		let previousRemoval = removal
		let isLast = backends.isEmpty
		let task = Task {
			await previousRemoval?.value
			await onRemove?(id)
			await push.deactivate(id, client: session?.client)
			await session?.destroy()
			BackendStorage(id).delete(keepingDevicePreferences: isLast)
			await ShareSuggestions.clear(id, from: donations, isLast: isLast)
		}
		removal = task
		await task.value
	}

	private func update(_ id: BackendID, _ change: (inout BackendProfile) -> Void) {
		guard let index = backends.firstIndex(where: { $0.id == id }) else {
			return
		}
		let previous = backends[index]
		change(&backends[index])
		if backends[index] != previous {
			registry.save(backends)
		}
	}

	func setName(_ name: String, for id: BackendID) {
		let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
		update(id) { $0.name = name.isEmpty ? nil : name }
	}

	func setConnectionMode(_ mode: BackendProfile.ConnectionMode, for id: BackendID) {
		update(id) { $0.connectionMode = mode }
		if mode == .eager {
			_ = session(for: id)
		}
		updateConnections()
	}

	func setAllowsNotifications(_ isAllowed: Bool, for id: BackendID) async {
		update(id) { $0.allowsNotifications = isAllowed }
		guard let session = session(for: id) else {
			return
		}
		if !isAllowed {
			await push.deactivate(id, client: session.client)
		} else if session.client.isInitialized, session.isConnected {
			await activatePush(session)
			await push.refreshBadge()
		}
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

	/// Makes sure that tests aren't affected by backends that were added by previous ones.
	private static func replaceBackends(with credentials: Credentials) {
		let registry = BackendRegistry()
		for backend in registry.load() where backend.id != .original {
			BackendStorage(backend.id).delete(keepingDevicePreferences: false)
		}
		BackendStorage(.original).saveLogin(credentials)
		registry.save([BackendProfile(id: .original, location: .remote(server: credentials.server))])
	}
	#endif
}

private struct DuplicateBackendError: LocalizedError {
	let errorDescription: String? = "This backend has already been added"
}
