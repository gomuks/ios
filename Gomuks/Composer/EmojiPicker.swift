import GomuksKit
import SwiftUI

extension ImageRequest {
	static func customEmoji(_ uri: ContentURI) -> Self {
		ImageRequest(uri: uri, maxPixelSize: 128)
	}
}

struct EmojiView: View {
	let emoji: Emoji
	let size: Double

	var body: some View {
		if let uri = emoji.customURI {
			RemoteImage(request: .customEmoji(uri)) { _ in
				Circle().fill(.fill.tertiary)
			}
			.frame(width: size, height: size)
		} else {
			Text(emoji.key).font(.system(size: size))
		}
	}
}

struct EmojiPicker: View {
	let room: RoomStore
	var allowsFreeform = false
	let onSelect: (Emoji) -> Void

	@Environment(Session.self) private var session
	@Environment(\.dismiss) private var dismiss
	@State private var query = ""

	private var sections: [(name: String, emoji: [Emoji])] {
		let custom = session.store.imagePacks(in: room)
			.map { (name: $0.name, emoji: $0.emojis.map(Emoji.init)) }
			.filter { !$0.emoji.isEmpty }
		let standard = EmojiCategory.standard.map { (name: $0.name, emoji: $0.emoji) }
		let all = custom + standard
		guard query.isEmpty else {
			let searchable = query.searchable
			let matches = all.flatMap(\.emoji).filter { searchable.isEmpty ? $0.key == query : $0.matches(searchable) }
			return [("Results", matches)]
		}
		let byKey = Dictionary(all.flatMap(\.emoji).map { ($0.key, $0) }) { first, _ in first }
		let frequent = session.store.frequentEmoji.prefix(24).compactMap { byKey[$0] }
		return (frequent.isEmpty ? [] : [("Frequently used", frequent)]) + all
	}

	var body: some View {
		NavigationStack {
			ScrollView {
				LazyVGrid(columns: [GridItem(.adaptive(minimum: 44))], spacing: 8, pinnedViews: .sectionHeaders) {
					ForEach(Array(sections.enumerated()), id: \.offset) { _, section in
						Section {
							ForEach(section.emoji) { emoji in
								Button {
									onSelect(emoji)
									dismiss()
								} label: {
									EmojiView(emoji: emoji, size: 32).frame(width: 44, height: 44)
								}
								.buttonStyle(.plain)
								.accessibilityLabel(emoji.title)
							}
						} header: {
							Text(section.name)
								.font(.subheadline.weight(.semibold))
								.foregroundStyle(.secondary)
								.padding(.vertical, 4)
								.padding(.horizontal, 10)
								.glassEffect()
								.frame(maxWidth: .infinity, alignment: .leading)
						}
					}
				}
				.padding(.horizontal)
				if allowsFreeform, !query.isEmpty {
					Button("React with “\(query)”") {
						onSelect(Emoji(freeform: query))
						dismiss()
					}
					.buttonStyle(.glass)
					.padding()
				}
			}
			.searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Search emoji")
			.modifier(SearchAutofocus())
			.autocorrectionDisabled()
			.navigationTitle("Emoji")
			.navigationBarTitleDisplayMode(.inline)
			.dialogKeys(cancel: { dismiss() })
			.toolbar {
				ToolbarItem(placement: .cancellationAction) {
					Button(role: .close) { dismiss() }
				}
			}
		}
		.presentationDetents([.medium, .large])
	}
}
