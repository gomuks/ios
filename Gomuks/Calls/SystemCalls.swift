import AVFoundation
import CallKit
import GomuksKit
import OSLog
import PushKit
import UIKit

private let log = Logger(subsystem: "app.gomuks.ios", category: "callkit")

/// Shows calls using the system interface with CallKit, and receives pushes for incoming calls with PushKit.
@MainActor
final class SystemCalls: NSObject {
	/// Macs and simulators don't have an interface for calls.
	static let isAvailable: Bool = {
		#if targetEnvironment(simulator)
		false
		#else
		!Platform.isMac
		#endif
	}()

	private let provider: CXProvider
	private let controller = CXCallController()
	private let pushes = PKPushRegistry(queue: .main)
	private unowned let calls: CallManager
	/// The state of the microphone that the system knows about.
	private var mutedCalls: Set<UUID> = []

	init(calls: CallManager) {
		self.calls = calls
		let configuration = CXProviderConfiguration()
		configuration.supportsVideo = true
		configuration.maximumCallGroups = 1
		configuration.maximumCallsPerCallGroup = 1
		configuration.supportedHandleTypes = [.generic]
		configuration.includesCallsInRecents = false
		configuration.iconTemplateImageData = UIImage(named: "Logo")?.pngData()
		provider = CXProvider(configuration: configuration)
		super.init()
		provider.setDelegate(self, queue: nil)
		pushes.delegate = self
		pushes.desiredPushTypes = [.voIP]
	}

	// MARK: Reporting to the system

	private func update(name: String, hasVideo: Bool) -> CXCallUpdate {
		let update = CXCallUpdate()
		update.localizedCallerName = name
		update.remoteHandle = CXHandle(type: .generic, value: name)
		update.hasVideo = hasVideo
		update.supportsHolding = false
		update.supportsGrouping = false
		update.supportsUngrouping = false
		update.supportsDTMF = false
		return update
	}

	/// Calls the completion handler with whether the call is ringing, which it won't be in focus modes, for example.
	///
	/// This must not wait for anything before reporting the call, as the system requires it to be done right away.
	func reportIncoming(_ call: CallManager.IncomingCall, completion: @escaping @MainActor (Bool) -> Void) {
		provider.reportNewIncomingCall(with: call.id, update: update(name: call.callerName, hasVideo: false)) { error in
			if let error {
				log.error("Incoming call wasn't shown: \(error)")
			}
			let isRinging = error == nil || (error as? CXErrorCodeIncomingCallError)?.code == .callUUIDAlreadyExists
			MainActor.assumeIsolated { completion(isRinging) }
		}
	}

	func start(_ id: UUID, name: String, hasVideo: Bool) async throws {
		let action = CXStartCallAction(call: id, handle: CXHandle(type: .generic, value: name))
		action.isVideo = hasVideo
		try await controller.request(CXTransaction(action: action))
		provider.reportCall(with: id, updated: update(name: name, hasVideo: hasVideo))
	}

	func reportConnected(_ id: UUID) {
		provider.reportOutgoingCall(with: id, connectedAt: nil)
	}

	func reportEnded(_ id: UUID, _ reason: CXCallEndedReason) {
		mutedCalls.remove(id)
		provider.reportCall(with: id, endedAt: nil, reason: reason)
	}

	func end(_ id: UUID) async throws {
		try await controller.request(CXTransaction(action: CXEndCallAction(call: id)))
	}

	func setMuted(_ id: UUID, _ isMuted: Bool) {
		guard mutedCalls.contains(id) != isMuted else {
			return
		}
		Task {
			do {
				try await controller.request(CXTransaction(action: CXSetMutedCallAction(call: id, muted: isMuted)))
			} catch {
				log.error("Failed to update microphone state: \(error)")
			}
		}
	}
}

extension SystemCalls: @MainActor CXProviderDelegate {
	func providerDidReset(_ provider: CXProvider) {
		mutedCalls = []
		calls.systemReset()
	}

	func provider(_ provider: CXProvider, perform action: CXStartCallAction) {
		calls.systemStarted(action.callUUID)
		provider.reportOutgoingCall(with: action.callUUID, startedConnectingAt: nil)
		action.fulfill()
	}

	func provider(_ provider: CXProvider, perform action: CXAnswerCallAction) {
		calls.answerFromSystem(action.callUUID)
		action.fulfill()
	}

	func provider(_ provider: CXProvider, perform action: CXEndCallAction) {
		mutedCalls.remove(action.callUUID)
		calls.endFromSystem(action.callUUID)
		action.fulfill()
	}

	func provider(_ provider: CXProvider, perform action: CXSetMutedCallAction) {
		if action.isMuted {
			mutedCalls.insert(action.callUUID)
		} else {
			mutedCalls.remove(action.callUUID)
		}
		calls.setMuted(action.isMuted, id: action.callUUID)
		action.fulfill()
	}

	func provider(_ provider: CXProvider, didActivate audioSession: AVAudioSession) {
		calls.audio.activate()
	}

	func provider(_ provider: CXProvider, didDeactivate audioSession: AVAudioSession) {
		calls.audio.deactivate()
	}
}

extension SystemCalls: @MainActor PKPushRegistryDelegate {
	func pushRegistry(_ registry: PKPushRegistry, didUpdate credentials: PKPushCredentials, for type: PKPushType) {
		Task { await calls.updatePushToken(credentials.token) }
	}

	func pushRegistry(_ registry: PKPushRegistry, didInvalidatePushTokenFor type: PKPushType) {
		Task { await calls.updatePushToken(nil) }
	}

	/// The system terminates the app if this doesn't report a call to CallKit, no matter what the push contains.
	func pushRegistry(
		_ registry: PKPushRegistry, didReceiveIncomingPushWith payload: PKPushPayload, for type: PKPushType,
		completion: @escaping () -> Void
	) {
		calls.receivePush(payload.dictionaryPayload, completion: completion)
	}
}
