import Foundation

/// A video track of the media library.
public struct CallVideo: Sendable, Equatable {
	public let track: any AnyObject & Sendable

	public init(track: any AnyObject & Sendable) {
		self.track = track
	}

	public static func == (left: Self, right: Self) -> Bool {
		left.track === right.track
	}
}

/// What a participant is currently sending.
public struct ParticipantMedia: Sendable, Equatable {
	public var isMuted = true
	public var isSpeaking = false
	public var camera: CallVideo?
	public var screen: CallVideo?

	public init() {}
}

/// Media that the user wants to send.
public struct LocalMedia: Sendable, Equatable {
	public var microphone: Bool
	public var camera: Bool
	public var screen: Bool

	public init(microphone: Bool = false, camera: Bool = false, screen: Bool = false) {
		self.microphone = microphone
		self.camera = camera
		self.screen = screen
	}

	var hasVideo: Bool { camera || screen }

	enum Kind: CaseIterable {
		case microphone, camera, screen
	}

	subscript(kind: Kind) -> Bool {
		get {
			switch kind {
			case .microphone: microphone
			case .camera: camera
			case .screen: screen
			}
		}
		set {
			switch kind {
			case .microphone: microphone = newValue
			case .camera: camera = newValue
			case .screen: screen = newValue
			}
		}
	}
}

public enum MediaConnectionState: Sendable, Equatable {
	case connected
	/// The connection was interrupted, but the media library is still trying to restore it.
	case reconnecting
	/// The connection was lost and can't be used anymore.
	case disconnected
}

/// A connection to one SFU. Only the connection to the user's own SFU is used for sending media.
///
/// The implementation is in the app, as extensions that use this package must not link the media library.
@MainActor
public protocol MediaConnection: AnyObject {
	var onStateChange: ((MediaConnectionState) -> Void)? { get set }
	/// Called with what everyone in the SFU is sending, including the user, by their identity.
	var onMediaChange: (([String: ParticipantMedia]) -> Void)? { get set }
	/// Called when the system or the user stops sharing the screen outside the app.
	var onScreenShareEnd: (() -> Void)? { get set }

	func connect(url: String, token: String) async throws
	func disconnect() async
	func install(_ key: RTCKey)
	/// Starts encrypting with one of the user's own keys that have been installed.
	func useKey(index: Int)
	/// Receives media only from the given identities.
	func subscribe(to identities: Set<String>)
	func setMicrophone(enabled: Bool) async throws
	func setCamera(enabled: Bool) async throws
	func setScreenShare(enabled: Bool) async throws
}

public struct MediaConnectionOptions: Sendable, Equatable {
	/// Whether the user's own media must be encrypted, and unencrypted media from others must be ignored.
	public let isEncrypted: Bool
	/// Whether the connection is used for sending media in addition to receiving it.
	public let isPublisher: Bool
}
