import GomuksKit
import SwiftUI

struct JSONText: View {
	let value: JSONValue

	private var source: String { String(decoding: value.serialized(pretty: true), as: UTF8.self) }

	var body: some View {
		SourceText(source: source)
			.ignoresSafeArea(edges: .bottom)
			.toolbar {
				ToolbarItem(placement: .topBarLeading) {
					Button("Copy", systemImage: "doc.on.doc") { UIPasteboard.general.string = source }
				}
			}
	}
}

/// SwiftUI doesn't draw text at all if it's too large, for example when an event has a long line.
private struct SourceText: UIViewRepresentable {
	let source: String

	func makeUIView(context: Context) -> UITextView {
		// TextKit 2 has the same problem as SwiftUI if a single paragraph is too large.
		let view = UITextView(usingTextLayoutManager: false)
		view.isEditable = false
		view.backgroundColor = .clear
		view.alwaysBounceVertical = true
		view.textContainerInset = UIEdgeInsets(top: 16, left: 11, bottom: 16, right: 11)
		view.adjustsFontForContentSizeCategory = true
		view.font = UIFontMetrics(forTextStyle: .footnote).scaledFont(
			for: .monospacedSystemFont(ofSize: 13, weight: .regular)
		)
		view.accessibilityIdentifier = "source-text"
		return view
	}

	func updateUIView(_ view: UITextView, context: Context) {
		// Replacing the text clears the selection.
		if view.text != source {
			view.text = source
		}
	}
}

struct EventSourceView: View {
	let event: Event

	var body: some View {
		JSONText(value: event.raw).navigationTitle("Event source")
	}
}

struct EditHistoryView: View {
	let context: RoomContext
	let event: Event
	@Environment(Session.self) private var session
	@State private var revisions: [EventRevision]?
	@State private var showsChanges = true

	var body: some View {
		List(revisions ?? []) { revision in
			StandaloneEvent(
				event: revision.event, context: context, changes: showsChanges ? revision.changes : nil
			)
		}
			.listStyle(.plain)
			.overlay {
				if revisions == nil {
					ProgressView()
				}
			}
			.navigationTitle("Edit history")
			.toolbar {
				ToolbarItem(placement: .topBarLeading) {
					Toggle("Show changes", systemImage: "plus.forwardslash.minus", isOn: $showsChanges)
				}
			}
			.task {
				do {
					revisions = try await session.client.getEditHistory(event, in: context.room)
				} catch {
					revisions = []
					session.errorMessage = error.localizedDescription
				}
			}
	}
}
