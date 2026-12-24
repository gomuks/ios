import GomuksKit
import SwiftUI

/// Suggests users and emoji based on the last word in the composer.
struct ComposerSuggestions: View {
	let context: RoomContext
	@Environment(Session.self) private var session
	@State private var members: [RoomMember] = []

	private enum Suggestion: Identifiable {
		case user(RoomMember)
		case emoji(Emoji)

		var id: String {
			switch self {
			case .user(let member): member.userID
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

	var body: some View {
		let suggestions = suggestions
		if !suggestions.isEmpty {
			ScrollView(.horizontal) {
				HStack(spacing: 6) {
					ForEach(suggestions) { suggestion in
						Button { select(suggestion) } label: { label(suggestion) }
							.buttonStyle(.glass)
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
	}

	@ViewBuilder
	private func label(_ suggestion: Suggestion) -> some View {
		HStack(spacing: 6) {
			switch suggestion {
			case .user(let member):
				AvatarView(userID: member.userID, profile: member.profile, size: 22)
				Text(member.displayName).lineLimit(1)
			case .emoji(let emoji):
				EmojiView(emoji: emoji, size: 20)
				Text(":\(emoji.name):").lineLimit(1)
			}
		}
		.font(.subheadline)
	}

	private func select(_ suggestion: Suggestion) {
		var draft = context.draft
		draft.removeLast(lastWord.count)
		switch suggestion {
		case .user(let member):
			draft += MatrixMarkdown.mention(member.userID, name: member.displayName)
		case .emoji(let emoji):
			draft += emoji.customURI == nil ? emoji.key : MatrixMarkdown.customEmoji(emoji.name, url: emoji.key)
			draft += " "
		}
		context.draft = draft
	}
}
