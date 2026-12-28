import GomuksKit
import SwiftUI

struct MessageButtonList: View {
	let event: Event
	let context: RoomContext

	@Environment(Session.self) private var session
	@Environment(\.openURL) private var openURL
	@Environment(\.theme) private var theme

	var body: some View {
		let rows = MessageButton.rows(in: event, ownUserID: session.client.userID)
		if !rows.isEmpty {
			VStack(alignment: .leading, spacing: 6) {
				ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
					ViewThatFits(in: .horizontal) {
						HStack(spacing: 6) {
							ForEach(row) { button($0, fillsWidth: true) }
						}
						FlowLayout(spacing: 6) {
							ForEach(row) { button($0, fillsWidth: false) }
						}
					}
				}
			}
			.frame(maxWidth: 420, alignment: .leading)
			.padding(.top, 2)
		}
	}

	private func button(_ button: MessageButton, fillsWidth: Bool) -> some View {
		let color = button.style.color(accent: theme.accent)
		return Button { press(button) } label: {
			HStack(spacing: 6) {
				icon(button)
				if !button.label.isEmpty {
					Text(button.label).lineLimit(1)
				}
			}
			.font(.subheadline.weight(.medium))
			.padding(.horizontal, 12)
			.frame(maxWidth: fillsWidth ? .infinity : 280)
			.frame(height: 38)
			.fixedSize(horizontal: !fillsWidth, vertical: false)
			.foregroundStyle(color ?? .primary)
			.background(
				color.map { AnyShapeStyle($0.opacity(0.18)) } ?? AnyShapeStyle(.fill.tertiary),
				in: .rect(cornerRadius: 10)
			)
			.contentShape(.rect(cornerRadius: 10))
		}
		.buttonStyle(.plain)
		.disabled(button.action == nil || event.isLocalEcho)
		.opacity(button.action == nil ? 0.5 : 1)
		.accessibilityLabel(button.label.isEmpty ? button.icon?.emoji ?? "Button" : button.label)
	}

	@ViewBuilder
	private func icon(_ button: MessageButton) -> some View {
		if let icon = button.icon {
			if let uri = icon.uri {
				RemoteImage(request: ImageRequest(uri: uri, isEncrypted: icon.isEncrypted, maxPixelSize: 256)) { _ in
					Text(icon.emoji ?? "")
				}
				.frame(width: button.label.isEmpty ? nil : 22, height: button.label.isEmpty ? 30 : 22)
				.frame(maxWidth: 120)
				.fixedSize()
			} else if let emoji = icon.emoji {
				Text(emoji)
			}
		}
	}

	private func press(_ button: MessageButton) {
		switch button.action {
		case .link(let url):
			if !session.open(url, from: context.room.roomID) {
				openURL(url)
			}
		case .copy(let text):
			context.textToCopy = text
		case .command(let command) where command.hidesInvocation && command.parameters.isEmpty:
			let (type, content) = button.press(CommandInvocation(command), on: event)
			session.perform { try await session.client.sendEvent(type, content, in: context.room) }
		case .command(let command):
			context.buttonPress = .init(button: button, command: command, event: event)
		case nil:
			break
		}
	}
}

extension MessageButton.Style {
	fileprivate func color(accent: Color) -> Color? {
		switch self {
		case .neutral: nil
		case .primary: accent
		case .secondary: .gray
		case .success: .green
		case .warning: .orange
		case .danger: .red
		}
	}
}
