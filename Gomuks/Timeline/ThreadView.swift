import GomuksKit
import SwiftUI

struct ThreadView: View {
	private let rootID: String
	@State private var context: RoomContext
	@State private var eventIDs: [String] = []
	@State private var nextBatch: String?
	@State private var hasLoaded = false
	@State private var isLoading = false
	@Environment(Session.self) private var session

	init(context: RoomContext, rootID: String) {
		self.rootID = rootID
		let threadContext = RoomContext(room: context.room, client: context.client, threadRoot: rootID)
		threadContext.ignoresPermissions = context.ignoresPermissions
		_context = State(initialValue: threadContext)
	}

	private var room: RoomStore { context.room }

	private var events: [Event] {
		let known = Set(eventIDs)
		let live = room.timeline.filter { $0.threadRoot == rootID && !known.contains($0.eventID) }
		let root = nextBatch == nil && !known.contains(rootID) ? room.event(rootID).map { [$0] } ?? [] : []
		return root + eventIDs.compactMap(room.event) + live
	}

	var body: some View {
		GeometryReader { geometry in
			let events = events
			let placeholders = room.placeholders.filter { $0.threadRoot == rootID }
			TimelineView(
				items: TimelineBuilder(room: room, preferences: session.preferences, options: .init(isThread: true))
					.build(events + placeholders),
				context: context, insets: geometry.safeAreaInsets, isLoading: isLoading || !hasLoaded,
				showsReceipts: false, usesBubbles: session.preferences.bool(.messageBubbles, roomID: room.roomID),
				onReachStart: loadMore
			)
			.ignoresSafeArea()
			.overlay(alignment: .top) { HeaderFade(height: geometry.safeAreaInsets.top) }
			.onChange(of: events.last?.eventID, initial: true) { _, last in
				context.lastThreadEvent = last?.hasPrefix("$") == true ? last : nil
			}
			.onChange(of: Set(events.map(\.eventID)), initial: true) { _, loaded in context.threadEvents = loaded }
		}
		.safeAreaInset(edge: .bottom, spacing: 0) { ComposerView(context: context) }
		.background { TimelineBackground() }
		.modifier(Themed(roomID: room.roomID, isTimeline: true))
		.navigationTitle("Thread")
		.toolbar {
			ToolbarItem(placement: .principal) {
				VStack(spacing: 0) {
					Text("Thread").font(.headline)
					Text(room.typingDescription(excluding: session.client.userID) ?? room.meta.displayName)
						.font(.caption)
						.foregroundStyle(.secondary)
				}
				.lineLimit(1)
				.padding(.leading, 16)
				.modifier(HeaderPill())
				.accessibilityElement(children: .combine)
				.accessibilityAddTraits(.isHeader)
			}
		}
		.task(id: room.typing) { room.typing.forEach { session.client.requestMember($0, in: room) } }
		.modifier(FileDropTarget(context: context))
		.modifier(MessageActions(context: context))
		.task {
			session.client.requestEvent(rootID, in: room)
			loadMore()
		}
	}

	private func loadMore() {
		guard !isLoading, !hasLoaded || nextBatch != nil else {
			return
		}
		isLoading = true
		session.perform {
			defer {
				isLoading = false
				hasLoaded = true
			}
			let page = try await session.client.loadThread(rootID, in: room, since: nextBatch ?? "")
			let known = Set(eventIDs)
			eventIDs = page.events.filter { !known.contains($0) } + eventIDs
			nextBatch = page.nextBatch
		}
	}
}
