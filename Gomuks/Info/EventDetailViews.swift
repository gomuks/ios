import GomuksKit
import SwiftUI

struct JSONText: View {
	let value: JSONValue

	var body: some View {
		let source = value.source
		SourceText(source: source)
			.ignoresSafeArea(edges: .bottom)
			.toolbar {
				ToolbarItem(placement: .topBarLeading) {
					Button("Copy", systemImage: "doc.on.doc") { UIPasteboard.general.string = source }
				}
			}
	}
}

extension JSONValue {
	fileprivate var source: String { String(decoding: serialized(pretty: true), as: UTF8.self) }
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
	let room: RoomStore
	@Environment(\.dismiss) private var dismiss

	var body: some View {
		SourceText(source: event.raw.source)
			.ignoresSafeArea(edges: .bottom)
			.navigationTitle("Event source")
			.toolbar {
				ToolbarItem(placement: .topBarLeading) {
					Menu("Copy", systemImage: "doc.on.doc") {
						Button("/raw Command", systemImage: "terminal") { copy(room.rawCommand(for: event)) }
						Button("/raw Command with Profile", systemImage: "person.crop.circle") {
							copy(room.rawCommand(for: event, includingProfile: true))
						}
						Button("Entire Event", systemImage: "curlybraces") { copy(event.raw.source) }
					}
				}
			}
	}

	private func copy(_ text: String) {
		UIPasteboard.general.string = text
		dismiss()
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
