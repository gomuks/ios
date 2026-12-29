import Foundation

/// What happened in a call, for displaying its events in the timeline.
public enum CallEvent: Sendable, Hashable {
	case started(isVideo: Bool)
	case joined
	case left
	case declined

	/// Returns nil for events that don't need to be shown, like invites, which are sent when starting a call.
	public init?(_ event: Event) {
		guard event.stateKey == nil else {
			return nil
		}
		switch event.type {
		case EventType.callDecline:
			self = .declined
		case EventType.callMember:
			switch event.content["member"]?["membership"]?.string {
			case "join" where event.localContent?.isCallRenewal == true:
				return nil
			case "join" where event.localContent?.isCallStart == true:
				self = .started(isVideo: event.content["application"]?["intent"]?.string == "m.video")
			case "join":
				self = .joined
			case "leave":
				self = .left
			default:
				return nil
			}
		default:
			return nil
		}
	}

	var description: String {
		switch self {
		case .started(let isVideo): isVideo ? "started a video call" : "started a call"
		case .joined: "joined the call"
		case .left: "left the call"
		case .declined: "declined the call"
		}
	}
}
