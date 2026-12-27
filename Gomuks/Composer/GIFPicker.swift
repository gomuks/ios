import GomuksKit
import SwiftUI

struct GIFPicker: View {
	let room: RoomStore
	let onSelect: (GIF) -> Void

	@Environment(Session.self) private var session
	@Environment(\.dismiss) private var dismiss
	@State private var query = ""
	@State private var results: [GIF] = []
	@State private var isLoading = true
	@State private var error: String?

	private var provider: GIFProvider {
		GIFProvider(rawValue: session.preferences.string(.gifProvider, roomID: room.roomID)) ?? .klipy
	}

	var body: some View {
		NavigationStack {
			ScrollView {
				LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 6)], spacing: 6) {
					ForEach(results) { gif in
						Button {
							dismiss()
							onSelect(gif)
						} label: {
							GIFPreview(gif: gif)
						}
						.buttonStyle(.plain)
						.accessibilityLabel(gif.title.isEmpty ? "GIF" : gif.title)
					}
				}
				.padding(.horizontal, 12)
			}
			.scrollDismissesKeyboard(.immediately)
			.overlay {
				if let error {
					ContentUnavailableView("Can't load GIFs", systemImage: "wifi.exclamationmark", description: Text(error))
				} else if results.isEmpty {
					if isLoading {
						ProgressView()
					} else {
						ContentUnavailableView.search(text: query)
					}
				}
			}
			.safeAreaInset(edge: .bottom) {
				Image("PoweredBy\(provider.name)")
					.resizable()
					.scaledToFit()
					.frame(height: 18)
					.padding(.horizontal, 12)
					.padding(.vertical, 8)
					.glassEffect()
					.accessibilityLabel("Powered by \(provider.name)")
			}
			.searchable(
				text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Search \(provider.name)"
			)
			.modifier(SearchAutofocus())
			.navigationTitle("GIFs")
			.navigationBarTitleDisplayMode(.inline)
			.dialogKeys(cancel: { dismiss() })
			.toolbar {
				ToolbarItem(placement: .cancellationAction) {
					Button(role: .close) { dismiss() }
				}
			}
		}
		.presentationDetents([.medium, .large])
		.task(id: query) { await search() }
	}

	private func search() async {
		do {
			if !query.isEmpty {
				try await Task.sleep(for: .milliseconds(500))
			}
			isLoading = true
			error = nil
			let results = try await provider.search(query.trimmingCharacters(in: .whitespaces))
			try Task.checkCancellation()
			self.results = results
			isLoading = false
		} catch {
			// Cancelled requests have various error types.
			if !Task.isCancelled {
				results = []
				isLoading = false
				self.error = error.localizedDescription
			}
		}
	}
}

private struct GIFPreview: View {
	let gif: GIF
	@State private var image: LoadedImage?

	private static let cache = {
		let cache = NSCache<NSURL, LoadedImage>()
		cache.countLimit = 50
		return cache
	}()

	var body: some View {
		Color(uiColor: .secondarySystemFill)
			.frame(height: 130)
			.overlay {
				if let image {
					if let data = image.animationData {
						AnimatedImage(data: data, firstFrame: image.image, contentMode: .fill)
					} else {
						Image(uiImage: image.image).resizable().scaledToFill()
					}
				}
			}
			.clipShape(.rect(cornerRadius: 10))
			.contentShape(.rect(cornerRadius: 10))
			.task { await load() }
	}

	private func load() async {
		image = Self.cache.object(forKey: gif.url as NSURL)
		guard image == nil, let data = try? await GIFProvider.download(gif),
			let loaded = try? await MediaLoader.decode(data, maxPixelSize: 512)
		else {
			return
		}
		Self.cache.setObject(loaded, forKey: gif.url as NSURL)
		image = loaded
	}
}
