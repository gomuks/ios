import GomuksKit
import SwiftUI

struct JSONText: View {
	let value: JSONValue

	private var source: String { String(decoding: value.serialized(pretty: true), as: UTF8.self) }

	var body: some View {
		ScrollView([.horizontal, .vertical]) {
			Text(source)
				.font(.footnote.monospaced())
				.textSelection(.enabled)
				.fixedSize()
				.padding()
		}
		.defaultScrollAnchor(.topLeading)
		.toolbar {
			ToolbarItem(placement: .topBarLeading) {
				Button("Copy", systemImage: "doc.on.doc") { UIPasteboard.general.string = source }
			}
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
