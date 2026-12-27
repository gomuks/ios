import GomuksKit
import SwiftUI

struct StickerPicker: View {
	let room: RoomStore
	let onSelect: (CustomEmoji) -> Void

	@Environment(Session.self) private var session
	@Environment(\.dismiss) private var dismiss
	@State private var query = ""

	private var packs: [(pack: ImagePack, stickers: [CustomEmoji])] {
		let searchable = query.searchable
		return session.store.imagePacks(in: room).map { pack in
			(pack, searchable.isEmpty ? pack.stickers : pack.stickers.filter { $0.matches(searchable) })
		}.filter { !$0.1.isEmpty }
	}

	var body: some View {
		NavigationStack {
			let packs = packs
			ScrollView {
				LazyVGrid(columns: [GridItem(.adaptive(minimum: 88))], spacing: 12, pinnedViews: .sectionHeaders) {
					ForEach(packs, id: \.pack.id) { pack, stickers in
						Section {
							ForEach(stickers) { sticker in
								Button {
									dismiss()
									onSelect(sticker)
								} label: {
									RemoteImage(request: sticker.uri.map { ImageRequest(uri: $0, maxPixelSize: 256) }) { _ in
										RoundedRectangle(cornerRadius: 12).fill(.fill.tertiary)
									}
									.frame(width: 88, height: 88)
									.contentShape(.rect)
								}
								.buttonStyle(.plain)
								.accessibilityLabel(sticker.title)
							}
						} header: {
							Text(pack.name)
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
			}
			.overlay {
				if packs.isEmpty {
					if query.isEmpty {
						ContentUnavailableView(
							"No stickers", systemImage: "face.dashed",
							description: Text("Sticker packs can be added in gomuks web.")
						)
					} else {
						ContentUnavailableView.search(text: query)
					}
				}
			}
			.searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Search stickers")
			.modifier(SearchAutofocus())
			.autocorrectionDisabled()
			.navigationTitle("Stickers")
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
