import GomuksKit
import SwiftUI

/// Suggests commands, or users, rooms and emoji based on the last word in the composer.
struct ComposerSuggestions: View {
	let context: RoomContext
	/// Whether to indicate that the first suggestion can be chosen with the keyboard.
	let highlightsFirst: Bool
	@Environment(Session.self) private var session
	@State private var members: [RoomMember] = []

	private enum Suggestion: Identifiable {
		case user(RoomMember)
		case room(RoomStore)
		case emoji(Emoji)

		var id: String {
			switch self {
			case .user(let member): member.userID
			case .room(let room): room.roomID
			case .emoji(let emoji): emoji.key
			}
		}
	}

	private var lastWord: Substring {
		context.draft.split(omittingEmptySubsequences: false) { $0.isWhitespace }.last ?? ""
	}

	private var suggestions: [Suggestion] {
		let query = String(lastWord.dropFirst())
		switch lastWord.first {
		case "@":
			return members.matching(query).prefix(8).map(Suggestion.user)
		case "#" where query.count >= 2:
			return session.store.roomsToMention(matching: query).prefix(8).map(Suggestion.room)
		case ":" where query.count >= 2 && !query.contains(":"):
			let searchable = query.searchable
			guard !searchable.isEmpty else {
				return []
			}
			let custom = session.store.imagePacks(in: context.room).flatMap(\.emojis).map(Emoji.init)
			return (custom + EmojiCategory.standard.flatMap(\.emoji)).lazy
				.filter { $0.matches(searchable) }.prefix(8).map(Suggestion.emoji)
		default:
			return []
		}
	}

	private var commands: [BotCommand] {
		guard context.editing == nil, context.draft.hasPrefix("/"), !context.draft.hasPrefix("//") else {
			return []
		}
		let query = String(context.draft.dropFirst())
		return context.commands.filter { $0.matches(query) }
	}

	var body: some View {
		let commands = commands
		if !commands.isEmpty {
			CommandList(
				commands: commands, room: context.room,
				highlighted: highlightsFirst && context.command == nil ? commands.first?.id : nil, onSelect: select
			)
		} else if context.editing == nil, let invocation = context.command, !invocation.command.parameters.isEmpty {
			Button {
				context.commandForm = .init(invocation: invocation)
			} label: {
				Label("Edit arguments", systemImage: "slider.horizontal.3").font(.subheadline)
			}
			.buttonStyle(.glass)
			.frame(maxWidth: .infinity, alignment: .leading)
		}
		let suggestions = suggestions
		if !suggestions.isEmpty {
			ScrollView(.horizontal) {
				HStack(spacing: 6) {
					ForEach(suggestions) { suggestion in
						Button { select(suggestion) } label: { label(suggestion) }
							.buttonStyle(.glass)
							.overlay {
								if highlightsFirst, suggestion.id == suggestions.first?.id {
									Capsule().strokeBorder(.tint, lineWidth: 2).allowsHitTesting(false)
								}
							}
					}
				}
			}
			.scrollIndicators(.hidden)
			.scrollClipDisabled()
		}
		Color.clear.frame(height: 0).task(id: lastWord.first == "@") {
			if lastWord.first == "@" {
				members = await context.room.members()
				try? await session.client.loadMembers(context.room)
				members = await context.room.members()
			}
		}
		.onChange(of: canAccept, initial: true) {
			context.acceptSuggestion = canAccept ? { acceptFirst() } : nil
		}
		.onDisappear { context.acceptSuggestion = nil }
	}

	/// Commands that have already been written completely are sent instead.
	private var canAccept: Bool { !suggestions.isEmpty || (context.command == nil && !commands.isEmpty) }

	private func acceptFirst() {
		if let suggestion = suggestions.first {
			select(suggestion)
		} else if context.command == nil, let command = commands.first {
			select(command)
		}
	}

	@ViewBuilder
	private func label(_ suggestion: Suggestion) -> some View {
		HStack(spacing: 6) {
			switch suggestion {
			case .user(let member):
				AvatarView(userID: member.userID, profile: member.profile, size: 22)
				Text(member.displayName).lineLimit(1)
			case .room(let room):
				AvatarView(room: room.meta, size: 22)
				Text(room.meta.name ?? room.roomID).lineLimit(1)
			case .emoji(let emoji):
				EmojiView(emoji: emoji, size: 20)
				Text(":\(emoji.name):").lineLimit(1)
			}
		}
		.font(.subheadline)
	}

	private func select(_ command: BotCommand) {
		if command.isPrefix {
			context.draft = "/\(command.name) "
		} else if command.parameters.isEmpty {
			context.draft = "/\(command.name)\(command.isInternal ? "" : command.source)"
		} else {
			context.draft = "/\(command.name)\(command.isInternal ? "" : command.source) "
			context.commandForm = .init(invocation: CommandInvocation(command))
		}
	}

	private func select(_ suggestion: Suggestion) {
		var draft = context.draft
		draft.removeLast(lastWord.count)
		switch suggestion {
		case .user(let member):
			draft += context.command == nil
				? MatrixMarkdown.mention(member.userID, name: member.displayName) : "\(member.userID) "
		case .room(let room):
			draft += roomMention(room)
		case .emoji(let emoji):
			draft += emoji.customURI == nil ? emoji.key : MatrixMarkdown.customEmoji(emoji.name, url: emoji.key)
			draft += " "
		}
		context.draft = draft
	}

	private func roomMention(_ room: RoomStore) -> String {
		let alias = room.meta.canonicalAlias
		let via = alias == nil ? room.viaServers(ownUserID: session.client.userID) : []
		guard context.command == nil else {
			return "\(alias ?? MatrixURI.matrixTo(room.roomID, via: via)?.absoluteString ?? room.roomID) "
		}
		return MatrixMarkdown.mention(
			alias ?? room.roomID, name: alias ?? room.meta.name ?? room.roomID, via: via
		)
	}
}

private struct CommandList: View {
	let commands: [BotCommand]
	let room: RoomStore
	let highlighted: BotCommand.ID?
	let onSelect: (BotCommand) -> Void

	var body: some View {
		ScrollView {
			LazyVStack(alignment: .leading, spacing: 0) {
				ForEach(commands) { command in
					Button { onSelect(command) } label: { label(command) }
						.buttonStyle(.plain)
						.background(command.id == highlighted ? AnyShapeStyle(.fill.secondary) : AnyShapeStyle(.clear))
				}
			}
			.padding(.vertical, 6)
		}
		.scrollBounceBehavior(.basedOnSize)
		.frame(maxHeight: 220)
		.fixedSize(horizontal: false, vertical: true)
		.clipShape(.rect(cornerRadius: 22))
		.glassEffect(in: .rect(cornerRadius: 22))
	}

	private func label(_ command: BotCommand) -> some View {
		HStack(spacing: 10) {
			if !command.isInternal {
				AvatarView(userID: command.source, profile: room.member(command.source), size: 24)
			}
			VStack(alignment: .leading, spacing: 1) {
				Text("""
					/\(Text(command.name).bold()) \(Text(command.parameters.filter { !$0.isOptional }.map { "{\($0.key)}" }
						.joined(separator: " ")).foregroundStyle(.secondary))
					""")
					.font(.subheadline.monospaced())
				if !command.description.isEmpty {
					Text(command.description).font(.caption).foregroundStyle(.secondary)
				}
			}
			.lineLimit(1)
		}
		.padding(.horizontal, 16)
		.padding(.vertical, 6)
		.frame(maxWidth: .infinity, alignment: .leading)
		.contentShape(.rect)
	}
}
