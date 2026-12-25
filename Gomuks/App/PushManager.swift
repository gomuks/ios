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
		let date = Date.now
	}

	private(set) var status = Status.disabled
	@ObservationIgnored private var lastRegistration: Registration?

	/// Asks for permission if it hasn't been asked yet, then requests a push token from the system.
	func activate(client: Client) async {
		do {
			guard try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) else {
				status = .denied
				await stop()
				// The identity is kept if this fails, so that it's tried again on the next connection.
				if let identity = KeychainItem.pushIdentity.load(), await unregister(identity, client: client) {
					KeychainItem.pushIdentity.delete()
				}
				return
			}
			if status != .enabled {
				status = .connecting
			}
			UIApplication.shared.registerForRemoteNotifications()
		} catch {
			registrationFailed(error)
		}
	}

	func registrationFailed(_ error: any Error) {
		status = .failed(error.localizedDescription)
	}

	func register(token: Data, client: Client?) async {
		guard let client else {
			return
		}
		let identity = KeychainItem.pushIdentity.load() ?? PushIdentity()
		if let last = lastRegistration, last.identity == identity, last.token == token,
			last.date.timeIntervalSinceNow > -12 * 60 * 60 {
			status = .enabled
			return
		}
		KeychainItem.pushIdentity.save(identity)
		do {
			try await client.registerPush(
				identity, token: token, appID: Bundle.main.bundleIdentifier ?? "", isSandbox: Self.usesSandbox
			)
			lastRegistration = Registration(identity: identity, token: token)
			status = .enabled
			log.info("Registered for push notifications")
		} catch {
			registrationFailed(error)
		}
	}

	func deactivate(client: Client) async {
		status = .disabled
		await stop()
		guard let identity = KeychainItem.pushIdentity.load() else {
			return
		}
		KeychainItem.pushIdentity.delete()
		await unregister(identity, client: client)
	}

	private func stop() async {
		// The system token is invalidated too, so pushes will stop even if the backend can't be reached.
		UIApplication.shared.unregisterForRemoteNotifications()
		lastRegistration = nil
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
	func update(_ unread: UnreadNotifications) async {
		try? await UNUserNotificationCenter.current().setBadgeCount(unread.count)
		await MessageNotification.removeDelivered { !unread.rooms.contains($0.roomID) }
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
