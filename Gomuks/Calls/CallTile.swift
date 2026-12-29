import GomuksKit
import LiveKit
import SwiftUI

extension CallVideo {
	var videoTrack: (any VideoTrack)? { track as? any VideoTrack }
}

/// The camera or screen of a participant, or their avatar if they aren't sending video.
struct CallTile: View {
	enum Content {
		case camera
		case screen
	}

	let participant: CallParticipant
	let room: RoomStore
	var content = Content.camera
	var showsName = true
	@Environment(\.theme) private var theme

	private var video: (any VideoTrack)? {
		(content == .camera ? participant.media.camera : participant.media.screen)?.videoTrack
	}
	private var name: String { participant.isLocal ? "You" : room.displayName(participant.userID) }
	private var isSpeaking: Bool { content == .camera && participant.media.isSpeaking }

	private var description: String {
		if content == .screen {
			return "Screen of \(name)"
		}
		let states: [String?] = [
			participant.media.isMuted ? "muted" : nil, isSpeaking ? "speaking" : nil, video == nil ? nil : "camera on",
		]
		return ([name] + states.compactMap(\.self)).joined(separator: ", ")
	}

	var body: some View {
		ZStack {
			if let video {
				SwiftUIVideoView(video, layoutMode: content == .screen ? .fit : .fill)
			} else {
				GeometryReader { geometry in
					AvatarView(
						userID: participant.userID, profile: room.member(participant.userID),
						size: min(128, min(geometry.size.width, geometry.size.height) * 0.5)
					)
					.frame(maxWidth: .infinity, maxHeight: .infinity)
				}
			}
		}
		.frame(maxWidth: .infinity, maxHeight: .infinity)
		.background(Color(.secondarySystemBackground))
		.overlay(alignment: .bottomLeading) {
			if showsName {
				label
			}
		}
		.clipShape(.rect(cornerRadius: 20))
		.overlay {
			RoundedRectangle(cornerRadius: 20)
				.strokeBorder(theme.accent, lineWidth: 3)
				.opacity(isSpeaking ? 1 : 0)
				.animation(.default, value: isSpeaking)
		}
		.accessibilityElement(children: .ignore)
		.accessibilityLabel(description)
		.accessibilityIdentifier("call-tile")
	}

	private var label: some View {
		HStack(spacing: 4) {
			if content == .screen {
				Image(systemName: "rectangle.on.rectangle")
			} else if participant.media.isMuted {
				Image(systemName: "mic.slash.fill")
			}
			Text(name).lineLimit(1)
		}
		.font(.footnote.weight(.medium))
		.dynamicTypeSize(...DynamicTypeSize.accessibility1)
		.padding(.horizontal, 10)
		.padding(.vertical, 5)
		.background(.regularMaterial, in: .capsule)
		.padding(8)
	}
}

/// Tiles that fill the available space, or scroll if they would be too small.
struct CallGrid: View {
	let participants: [CallParticipant]
	let room: RoomStore

	private static let spacing = 8.0
	private static let minHeight = 130.0

	var body: some View {
		GeometryReader { geometry in
			let columns = Self.columns(count: participants.count, size: geometry.size)
			let rows = (participants.count + columns - 1) / columns
			let height = (geometry.size.height - Double(rows - 1) * Self.spacing) / Double(rows)
			ScrollView {
				LazyVGrid(
					columns: Array(repeating: GridItem(spacing: Self.spacing), count: columns), spacing: Self.spacing
				) {
					ForEach(participants) { participant in
						CallTile(participant: participant, room: room)
							.frame(height: max(Self.minHeight, height))
					}
				}
			}
			.scrollBounceBehavior(.basedOnSize)
		}
	}

	/// Finds the number of columns with the largest squares, and the most columns if the squares have the same size.
	static func columns(count: Int, size: CGSize) -> Int {
		let options = 1...max(1, min(count, Int(size.width / minHeight)))
		return options.max {
			(side(columns: $0, count: count, size: size), $0) < (side(columns: $1, count: count, size: size), $1)
		} ?? 1
	}

	private static func side(columns: Int, count: Int, size: CGSize) -> Double {
		let rows = (count + columns - 1) / columns
		return min(size.width / Double(columns), max(minHeight, size.height / Double(rows)))
	}
}
