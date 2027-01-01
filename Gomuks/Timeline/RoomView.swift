import GomuksKit
import SwiftUI

struct RoomView: View {
	let context: RoomContext

	@Environment(Session.self) private var session
	@Environment(\.scenePhase) private var scenePhase
	@State private var width = Double.infinity
	@State private var isConfirmingCall = false

	private var room: RoomStore { context.room }
	private var client: Client { session.client }

	var body: some View {
		timeline
			.safeAreaInset(edge: .top, spacing: 0) {
				OngoingCallBanner(room: room)
			}
			.safeAreaInset(edge: .bottom, spacing: 0) {
				ComposerView(context: context)
					.overlay(alignment: .topTrailing) { scrollToBottomButton }
			}
			.background { TimelineBackground() }
			.modifier(Themed(roomID: room.roomID, isTimeline: true))
			.onGeometryChange(for: Double.self) { $0.size.width } action: { width = $0 }
			.navigationBarTitleDisplayMode(.inline)
			.toolbar { toolbar }
			.modifier(CallConfirmation(room: room, isPresented: $isConfirmingCall))
			.modifier(FileDropTarget(context: context))
			.modifier(MessageActions(context: context))
			.task {
				session.perform { try await client.loadRoomState(room) }
			}
			.onAppear { room.touch() }
			.onDisappear { room.touch() }
			.onChange(of: session.jumpTarget?.eventID, initial: true) {
				if let target = session.jumpTarget, target.roomID == room.roomID {
					session.jumpTarget = nil
					session.perform { try await context.jump(to: target.eventID) }
				}
			}
	}

	private var timeline: some View {
		GeometryReader { geometry in
			let events = room.detached == nil ? room.timeline + room.placeholders : room.visibleTimeline
			let items = TimelineBuilder(room: room, preferences: client.preferences).build(events)
			let hiddenEvents = events.firstIndex {
				$0.rowID == items.first?.event.rowID || $0.rowID == context.continuedFrom
			} ?? events.count
			TimelineView(
				items: items, context: context, insets: geometry.safeAreaInsets,
				isLoading: room.detached?.hasOlder ?? room.hasMoreHistory, isLive: room.detached == nil,
				isPaused: hiddenEvents >= RoomContext.hiddenEventLimit,
				usesBubbles: client.preferences.bool(.messageBubbles, roomID: room.roomID),
				onReachStart: loadOlder, onReachEnd: loadNewer,
				onContinue: { context.continuedFrom = events.first?.rowID }
			)
			.ignoresSafeArea()
			.overlay(alignment: .top) { HeaderFade(height: geometry.safeAreaInsets.top) }
			.overlay {
				if context.isJumping {
					ProgressView().padding(20).glassEffect(.regular, in: .circle)
				} else if items.isEmpty, !room.hasMoreHistory {
					ContentUnavailableView("No messages", systemImage: "bubble")
				}
			}
			.onChange(of: ReadState(
				newest: items.last?.id,
				isVisible: scenePhase == .active && context.isShowingNewest && !context.isJumping,
				isInitialized: client.isInitialized
			), initial: true) { _, state in
				if state.isVisible, state.isInitialized, state.newest != nil {
					Task { try? await client.markRead(room) }
				}
			}
			// The history and state are dropped when resuming fails, so they have to be loaded again after reconnecting.
			.task(id: client.isInitialized && room.timeline.isEmpty) {
				if client.isInitialized, room.timeline.isEmpty {
					session.perform { try await client.loadRoomState(room) }
					loadHistory()
				}
			}
		}
	}

	private struct ReadState: Equatable {
		let newest: EventRowID?
		let isVisible: Bool
		let isInitialized: Bool
	}

	private func loadHistory() {
		guard client.isInitialized else {
			return
		}
		session.perform { try await client.loadMoreHistory(room) }
	}

	private func loadOlder() {
		guard let detached = room.detached else {
			loadHistory()
			return
		}
		session.perform { try await client.loadOlder(detached, in: room) }
	}

	private func loadNewer() {
		if let detached = room.detached {
			session.perform { try await client.loadNewer(detached, in: room) }
		}
	}

	@ViewBuilder
	private var scrollToBottomButton: some View {
		if !context.isShowingNewest {
			Button("Scroll to bottom", systemImage: "chevron.down") { context.scrollToBottom() }
				.labelStyle(.iconOnly)
				.font(.body.weight(.semibold))
				.frame(width: 44, height: 44)
				.contentShape(.circle)
				.buttonStyle(.plain)
				.glassEffect(.regular.interactive(), in: .circle)
				.padding(.trailing, 12)
				.offset(y: -52)
				.transition(.scale.combined(with: .opacity))
		}
	}

	private var showsCallButton: Bool { room.meta.dmUserID != nil && client.canCall(in: room) }

	private var maxHeaderWidth: Double {
		let buttonWidth = 74.0
		let trailingWidth = switch (showsCallButton, !room.pinnedEvents.isEmpty) {
		case (false, false): 16.0
		case (true, true): buttonWidth + 44
		default: buttonWidth
		}
		return max(0, width - buttonWidth - trailingWidth)
	}

	@ToolbarContentBuilder
	private var toolbar: some ToolbarContent {
		ToolbarItem(placement: .principal) {
			WidthLimit(width: maxHeaderWidth) {
				Button {
					session.panel = .room(room.roomID)
				} label: {
					RoomHeader(room: room)
						.frame(maxWidth: .infinity, alignment: .leading)
						.padding(.leading, 6)
						.modifier(HeaderPill())
				}
				.buttonStyle(.plain)
				.accessibilityHint("Opens room info")
				.accessibilityIdentifier("room-header")
			}
		}
		if showsCallButton {
			ToolbarItem(placement: .primaryAction) { CallButton(room: room, isConfirming: $isConfirmingCall) }
		}
		if !room.pinnedEvents.isEmpty {
			ToolbarItem(placement: .primaryAction) {
				Button("Pinned messages", systemImage: "pin") {
					session.panel = .pinnedMessages(room.roomID)
				}
			}
		}
	}
}

private struct RoomHeader: View {
	let room: RoomStore
	@Environment(Session.self) private var session

	var body: some View {
		let typing = room.typingDescription(excluding: session.client.userID)
		HStack(spacing: 8) {
			AvatarView(room: room.meta, size: 32)
			VStack(alignment: .leading, spacing: 0) {
				HStack(spacing: 4) {
					Text(room.meta.displayName).font(.headline).lineLimit(1)
					if room.meta.isEncrypted {
						Image(systemName: "lock.fill")
							.font(.caption2)
							.foregroundStyle(.secondary)
							.accessibilityLabel("Encrypted")
					}
				}
				subtitle(typing: typing)
					.font(.caption)
					.foregroundStyle(.secondary)
					.lineLimit(1)
			}
		}
		.animation(.default, value: typing)
		.task(id: room.typing) { room.typing.forEach { session.client.requestMember($0, in: room) } }
	}

	private func subtitle(typing: String?) -> some View {
		ZStack(alignment: .leading) {
			if let topic = room.meta.topic {
				// Removing the topic would change the width of the header, which moves it as it's centered.
				Text(topic.split(separator: "\n").first.map(String.init) ?? "")
					.opacity(typing == nil ? 1 : 0)
					.accessibilityHidden(typing != nil)
			}
			if let typing {
				HStack(spacing: 4) {
					Image(systemName: "ellipsis")
						.symbolEffect(.variableColor.iterative, options: .repeating)
						.accessibilityHidden(true)
					Text(typing)
				}
				.transition(.opacity)
			}
		}
	}
}

/// Navigation bars ignore the available space and use the ideal width of the title after cancelling a back swipe.
///
/// Content that doesn't fit gets the entire width. Truncated text is as wide as the characters that fit, so using its size
/// would make the edges jump back and forth while the available space is changing.
private struct WidthLimit: Layout {
	let width: Double

	func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
		guard let content = subviews.first else { return .zero }
		let ideal = content.sizeThatFits(ProposedViewSize(width: nil, height: proposal.height))
		return CGSize(width: min(ideal.width, proposal.width ?? width, width), height: ideal.height)
	}

	func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
		let size = ProposedViewSize(width: min(bounds.width, width), height: bounds.height)
		subviews.first?.place(at: bounds.origin, proposal: size)
	}
}

struct HeaderPill: ViewModifier {
	func body(content: Content) -> some View {
		content
			.padding(.trailing, 16)
			.frame(height: 44)
			.contentShape(.capsule)
			.glassEffect(.regular.interactive(), in: .capsule)
	}
}

/// Softens messages that are scrolled behind the status bar and the glass of the navigation bar.
struct HeaderFade: View {
	let height: Double
	@Environment(\.theme) private var theme

	var body: some View {
		Rectangle()
			.fill(theme.background.map(AnyShapeStyle.init) ?? AnyShapeStyle(.background))
			.mask {
				LinearGradient(
					stops: [
						.init(color: .black.opacity(0.85), location: 0), .init(color: .black.opacity(0.6), location: 0.5),
						.init(color: .clear, location: 1),
					],
					startPoint: .top, endPoint: .bottom
				)
			}
			.frame(height: height + 16)
			.offset(y: -height)
			.allowsHitTesting(false)
			.accessibilityHidden(true)
	}
}

/// Sheets and dialogs opened from the menu of a message.
struct MessageActions: ViewModifier {
	@Bindable var context: RoomContext
	@Environment(Session.self) private var session
	@State private var reason = ""

	func body(content: Content) -> some View {
		content
			.sheet(item: $context.buttonPress) { press in
				CommandForm(
					invocation: CommandInvocation(press.command), room: context.room,
					title: press.button.label.isEmpty ? "Press button" : press.button.label, preview: press.button.preview
				) { invocation in
					let (type, content) = press.button.press(invocation, on: press.event)
					session.perform { try await session.client.sendEvent(type, content, in: context.room) }
				}
			}
			.alert(
				"Copy this text?",
				isPresented: Binding { context.textToCopy != nil } set: { if !$0 { context.textToCopy = nil } },
				presenting: context.textToCopy
			) { text in
				Button("Copy") { UIPasteboard.general.string = text }
				Button("Cancel", role: .cancel) {}
			} message: { text in
				Text(text)
			}
			.sheet(item: $context.selectionTarget) { TextSelectionView(event: $0) }
			.sheet(item: $context.reactionTarget) { event in
				EmojiPicker(room: context.room, allowsFreeform: true) { emoji in
					session.perform {
						try await session.client.toggleReaction(
							emoji.key, shortcode: emoji.name, to: event, in: context.room
						)
					}
				}
			}
			.alert(
				context.reasonPrompt?.action == .report ? "Report message" : "Remove message",
				isPresented: Binding { context.reasonPrompt != nil } set: { if !$0 { context.reasonPrompt = nil } },
				presenting: context.reasonPrompt
			) { prompt in
				TextField("Reason (optional)", text: $reason)
				Button(prompt.action == .report ? "Send Report" : "Remove", role: .destructive) { confirm(prompt) }
				Button("Cancel", role: .cancel) { reason = "" }
			} message: { prompt in
				Text(prompt.action == .report
					? "Report this message to your homeserver administrator?"
					: "Permanently remove the content of this event?")
			}
	}

	private func confirm(_ prompt: RoomContext.ReasonPrompt) {
		let reason = reason
		self.reason = ""
		session.perform {
			switch prompt.action {
			case .report: try await session.client.report(prompt.event, in: context.room, reason: reason)
			case .redact: try await session.client.redact(prompt.event.eventID, in: context.room, reason: reason)
			}
		}
	}
}
