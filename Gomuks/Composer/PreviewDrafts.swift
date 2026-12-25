import GomuksKit
import Observation
import SwiftUI

/// Link previews that will be bundled in the next message.
@MainActor @Observable
final class PreviewDrafts {
	private(set) var previews: [JSONValue] = []
	private(set) var loading: Set<String> = []
	private var links: [String] = []

	var suggestions: [String] {
		let added = Set(previews.compactMap(LinkFinder.matchedURL))
		return links.filter { !added.contains($0) }
	}

	func update(text: String) {
		links = LinkFinder.previewableURLs(in: text)
		previews.removeAll { !links.contains(LinkFinder.matchedURL(of: $0) ?? "") }
	}

	func reset(to previews: [JSONValue] = []) {
		self.previews = previews
		loading = []
		links = []
	}

	func remove(_ preview: JSONValue) {
		previews.removeAll { $0 == preview }
	}

	func load(_ link: String, client: Client, encrypt: Bool) async throws {
		guard loading.insert(link).inserted else {
			return
		}
		defer { loading.remove(link) }
		var preview = try await client.getURLPreview(link, encrypt: encrypt)
		if case .object(var fields) = preview, LinkFinder.matchedURL(of: preview) == nil {
			fields["matched_url"] = .string(link)
			preview = .object(fields)
		}
		if links.contains(link), LinkFinder.matchedURL(of: preview) == link {
			previews.append(preview)
		}
	}
}

struct PreviewDraftBar: View {
	let context: RoomContext
	@Environment(Session.self) private var session

	private var drafts: PreviewDrafts { context.previews }

	var body: some View {
		VStack(alignment: .leading, spacing: 4) {
			ForEach(Array(drafts.previews.enumerated()), id: \.offset) { _, preview in
				HStack(alignment: .top, spacing: 0) {
					URLPreviewView(preview: preview, showsImage: true, maxImageHeight: 100)
						.frame(maxWidth: .infinity, alignment: .leading)
					CancelButton { withAnimation(.keyboard) { drafts.remove(preview) } }
				}
				.transition(.composerBar)
			}
			ForEach(drafts.suggestions, id: \.self) { link in
				Button {
					session.perform {
						try await drafts.load(link, client: session.client, encrypt: context.room.meta.isEncrypted)
					}
				} label: {
					HStack(spacing: 6) {
						if drafts.loading.contains(link) {
							ProgressView().controlSize(.mini)
						} else {
							Image(systemName: "link")
						}
						Text("Preview \(link)").lineLimit(1).truncationMode(.middle)
					}
					.font(.caption)
					.padding(.vertical, 6)
				}
				.buttonStyle(.plain)
				.foregroundStyle(.tint)
				.disabled(drafts.loading.contains(link))
			}
		}
		.padding(.leading, 12)
		.padding(.trailing, 6)
		.padding(.top, drafts.previews.isEmpty && drafts.suggestions.isEmpty ? 0 : 8)
	}
}
