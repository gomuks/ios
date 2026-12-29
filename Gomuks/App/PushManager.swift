import GomuksKit
import Observation
import OSLog
import UIKit
import UserNotifications

private let log = Logger(subsystem: "app.gomuks.ios", category: "push")

/// Registers the device for push notifications and keeps delivered notifications in sync with the room list.
@MainActor @Observable
final class PushManager {
	enum Status: Equatable {
		case disabled, connecting, denied, enabled
		case failed(String)
	}

	private struct Registration {
		let identity: PushIdentity
		let token: Data
		let voipToken: Data?
		let date = Date.now
	}

	private var statuses: [BackendID: Status] = [:]
	@ObservationIgnored private let registry: BackendRegistry
	@ObservationIgnored private var clients: [BackendID: Client] = [:]
	@ObservationIgnored private var registrations: [BackendID: Registration] = [:]
	/// The system provides the token again whenever another backend connects.
	@ObservationIgnored private var registering: Set<BackendID> = []
	@ObservationIgnored private var token: Data?
	/// The token for incoming calls, which is requested separately from the one for notifications.
	@ObservationIgnored private var voipToken: Data?

	init(registry: BackendRegistry) {
		self.registry = registry
	}

	func status(for id: BackendID) -> Status {
		statuses[id] ?? .disabled
	}

	/// Asks for permission if it hasn't been asked yet, then requests a push token from the system.
	func activate(_ client: Client) async {
		let storage = client.storage
		clients[storage.id] = client
		do {
			guard try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) else {
				statuses[storage.id] = .denied
				await stop()
				// The identity is kept if this fails, so that it's tried again on the next connection.
				if let identity = storage.pushIdentity.load(), await unregister(identity, client: client) {
					storage.pushIdentity.delete()
				}
				return
			}
			if status(for: storage.id) != .enabled {
				statuses[storage.id] = .connecting
			}
			UIApplication.shared.registerForRemoteNotifications()
		} catch {
			statuses[storage.id] = .failed(error.localizedDescription)
		}
	}

	func registrationFailed(_ error: any Error) {
		for id in clients.keys {
			statuses[id] = .failed(error.localizedDescription)
		}
	}

	func setVoIPToken(_ voipToken: Data?) async {
		self.voipToken = voipToken
		if let token {
			await register(token: token)
		}
	}

	func register(token: Data) async {
		self.token = token
		await withDiscardingTaskGroup { group in
			// Backends that aren't connected are registered the next time they are.
			for client in clients.values where client.status == .connected {
				group.addTask { await self.register(client, token: token) }
			}
		}
	}

	private func register(_ client: Client, token: Data) async {
		let storage = client.storage
		let identity = storage.pushIdentity.load() ?? PushIdentity()
		if let last = registrations[storage.id], last.identity == identity, last.token == token,
			last.voipToken == voipToken, last.date.timeIntervalSinceNow > -12 * 60 * 60 {
			statuses[storage.id] = .enabled
			return
		}
		guard registering.insert(storage.id).inserted else {
			return
		}
		defer { registering.remove(storage.id) }
		storage.pushIdentity.save(identity)
		let voipToken = voipToken
		let newStatus: Status
		var registration: Registration?
		do {
			try await client.registerPush(
				identity, token: token, voipToken: voipToken, appID: Bundle.main.bundleIdentifier ?? "",
				isSandbox: Self.usesSandbox
			)
			registration = Registration(identity: identity, token: token, voipToken: voipToken)
			newStatus = .enabled
			log.info("Registered for push notifications")
		} catch {
			newStatus = .failed(error.localizedDescription)
		}
		// Notifications may have been disabled during the request.
		if clients[storage.id] === client {
			registrations[storage.id] = registration ?? registrations[storage.id]
			statuses[storage.id] = newStatus
			if registration != nil, self.voipToken != voipToken {
				Task { await register(client, token: token) }
			}
		}
	}

	/// Stops notifications from a backend that was removed or whose notifications were disabled.
	func deactivate(_ id: BackendID, client: Client?) async {
		clients[id] = nil
		statuses[id] = nil
		registrations[id] = nil
		await MessageNotification.removeDelivered(from: id)
		if registry.load().contains(where: \.allowsNotifications) {
			await refreshBadge()
		} else {
			await stop()
		}
		let storage = BackendStorage(id)
		guard let identity = storage.pushIdentity.load() else {
			return
		}
		storage.pushIdentity.delete()
		if let client {
			await unregister(identity, client: client)
		}
	}

	private func stop() async {
		// The system token is invalidated too, so pushes will stop even if the backend can't be reached.
		UIApplication.shared.unregisterForRemoteNotifications()
		registrations = [:]
		token = nil
		let center = UNUserNotificationCenter.current()
		center.removeAllDeliveredNotifications()
		try? await center.setBadgeCount(0)
	}

	@discardableResult
	private func unregister(_ identity: PushIdentity, client: Client) async -> Bool {
		let request = Task { try await client.unregisterPush(identity) }
		let timeout = Task {
			try await Task.sleep(for: .seconds(5))
			request.cancel()
		}
		defer { timeout.cancel() }
		do {
			try await request.value
			log.info("Unregistered push notifications")
			return true
		} catch {
			log.error("Failed to unregister push notifications: \(error)")
			return false
		}
	}

	/// Updates the badge and removes notifications for rooms that have been read.
	func update(_ unread: UnreadNotifications, for id: BackendID) async {
		await setUnreadCount(unread.count, for: id)
		await MessageNotification.removeDelivered(from: id) { !unread.rooms.contains($0.roomID) }
	}

	func setUnreadCount(_ count: Int, for id: BackendID) async {
		BackendStorage(id).unreadCount.save(count)
		await refreshBadge()
	}

	func refreshBadge() async {
		try? await UNUserNotificationCenter.current().setBadgeCount(registry.totalUnread())
	}

	/// Builds installed directly from Xcode use Apple's sandbox servers, while TestFlight and the App Store don't.
	private static let usesSandbox: Bool = {
		#if targetEnvironment(simulator)
		true
		#else
		// Apps installed through TestFlight or the App Store don't have a provisioning profile.
		guard let path = Bundle.main.path(forResource: "embedded", ofType: "mobileprovision"),
			let profile = try? Data(contentsOf: URL(filePath: path)),
			let start = profile.range(of: Data("<?xml".utf8)),
			let end = profile.range(of: Data("</plist>".utf8), in: start.lowerBound..<profile.endIndex),
			let plist = try? PropertyListSerialization.propertyList(
				from: profile[start.lowerBound..<end.upperBound], format: nil
			) as? [String: Any]
		else {
			return false
		}
		return (plist["Entitlements"] as? [String: Any])?["aps-environment"] as? String == "development"
		#endif
	}()
}

struct UnreadNotifications: Equatable {
	let rooms: Set<String>
	let count: Int

	/// Returns nil if the room list isn't up to date.
	@MainActor
	init?(_ client: Client) {
		guard client.isInitialized else {
			return nil
		}
		let unread = client.store.roomList.filter { $0.unreadNotifications > 0 }
		rooms = Set(unread.map(\.roomID))
		count = unread.reduce(0) { $0 + $1.unreadNotifications }
	}
}
