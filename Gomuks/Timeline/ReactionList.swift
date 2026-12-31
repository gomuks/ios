import GomuksKit
import SwiftUI

struct ReactionList: View {
	let event: Event
	let room: RoomStore
	@Environment(Session.self) private var session

	private var reactions: [(key: String, count: Int)] {
		event.reactions.filter { $0.value > 0 }
			.map { (key: $0.key, count: $0.value) }
			.sorted { ($1.count, $0.key) < ($0.count, $1.key) }
	}

	var body: some View {
		let powerLevels = room.powerLevels
		let ownLevel = powerLevels.level(of: session.client.userID)
		let canReact = ownLevel >= powerLevels.level(forEvent: EventType.reaction)
		let canUnreact = ownLevel >= powerLevels.level(forEvent: EventType.redaction)
		FlowLayout(spacing: 6) {
			ForEach(reactions, id: \.key) { reaction in
				let isOwn = event.ownReactions[reaction.key]?.isEmpty == false
				ReactionButton(
					event: event, room: room, reaction: reaction.key, count: reaction.count, isOwn: isOwn,
					canToggle: isOwn ? canUnreact : canReact
				)
			}
		}
		.padding(.top, 2)
	}
}

private struct ReactionButton: View {
	let event: Event
	let room: RoomStore
	let reaction: String
	let count: Int
	let isOwn: Bool
	let canToggle: Bool

	@Environment(Session.self) private var session
	@State private var isLoading = false
	@State private var senders: [String]?

	var body: some View {
		HStack(spacing: 4) {
			if let uri = ContentURI(reaction), reaction.hasPrefix("mxc://") {
				RemoteImage(request: ImageRequest(uri: uri, maxPixelSize: 128)) { _ in Color.clear }
					.frame(height: 18)
					.frame(maxWidth: 60)
					.fixedSize()
			} else {
				Text(reaction).lineLimit(1).frame(maxWidth: 160).fixedSize()
			}
			Text(count, format: .number).monospacedDigit().foregroundStyle(isOwn ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
		}
		.font(.subheadline)
		.padding(.horizontal, 9)
		.padding(.vertical, 4)
		.background(isOwn ? AnyShapeStyle(.tint.opacity(0.15)) : AnyShapeStyle(.fill.tertiary), in: .capsule)
		.overlay { Capsule().strokeBorder(isOwn ? AnyShapeStyle(.tint) : AnyShapeStyle(.clear)) }
		.opacity(isLoading ? 0.5 : 1)
		.padding(.vertical, 6)
		.contentShape(.rect)
		.onTapGesture(perform: toggle)
		.onLongPressGesture(perform: loadSenders)
		.padding(.vertical, -6)
		.popover(isPresented: Binding { senders != nil } set: { if !$0 { senders = nil } }) {
			Text("\(humanJoin(senders ?? [])) reacted with \(reaction.hasPrefix("mxc://") ? "a custom emoji" : reaction)")
				.font(.footnote)
				.padding()
				.frame(maxWidth: 280)
				.presentationCompactAdaptation(.popover)
		}
		.accessibilityElement(children: .combine)
		.accessibilityAddTraits(isOwn ? .isSelected : [])
		.accessibilityAddTraits(canToggle ? .isButton : [])
		.accessibilityAction { toggle() }
	}

	private func toggle() {
		guard canToggle, !isLoading else {
			return
		}
		isLoading = true
		session.perform {
			defer { isLoading = false }
			try await session.client.toggleReaction(reaction, to: event, in: room)
		}
	}

	private func loadSenders() {
		session.perform {
			let events = try await session.client.relatedEvents(to: event, in: room, relation: "m.annotation")
			let matching = events.filter {
				$0.redactedBy == nil && $0.content["m.relates_to"]?["key"]?.string == reaction
			}
			matching.forEach { session.client.requestMember($0.sender, in: room) }
			senders = matching.map { room.displayName($0.sender) }
		}
	}
}

struct FlowLayout: Layout {
	var spacing = 6.0

	func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
		arrange(subviews, width: proposal.width ?? .infinity).size
	}

	func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
		for (subview, origin) in zip(subviews, arrange(subviews, width: bounds.width).origins) {
			subview.place(at: CGPoint(x: bounds.minX + origin.x, y: bounds.minY + origin.y), proposal: .unspecified)
		}
	}

	private func arrange(_ subviews: Subviews, width: Double) -> (origins: [CGPoint], size: CGSize) {
		var origins: [CGPoint] = []
		var x = 0.0, y = 0.0, rowHeight = 0.0, maxX = 0.0
		for subview in subviews {
			let size = subview.sizeThatFits(.unspecified)
			if x > 0, x + size.width > width {
				x = 0
				y += rowHeight + spacing
				rowHeight = 0
			}
			origins.append(CGPoint(x: x, y: y))
			x += size.width + spacing
			maxX = max(maxX, x - spacing)
			rowHeight = max(rowHeight, size.height)
		}
		return (origins, CGSize(width: maxX, height: y + rowHeight))
	}
}
