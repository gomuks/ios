import GomuksKit
import SwiftUI

struct MessageSearchView: View {
	let context: RoomContext

	@Environment(Session.self) private var session
	@State private var query = ""
	@State private var isLocal: Bool
	@State private var isSortedByTime = true
	@State private var results: [String] = []
	@State private var nextBatch: String?
	@State private var isLoading = false
	@State private var error: String?

	private struct Parameters: Hashable {
		let query: String
		let isLocal: Bool
		let isSortedByTime: Bool
	}

	private var room: RoomStore { context.room }
	private var parameters: Parameters {
		Parameters(
			query: query.trimmingCharacters(in: .whitespaces), isLocal: isLocal, isSortedByTime: isSortedByTime
		)
	}

	init(context: RoomContext) {
		self.context = context
		_isLocal = State(initialValue: context.room.meta.isEncrypted)
	}

	var body: some View {
		List {
			ForEach(results.compactMap(room.event), id: \.eventID) { event in
				StandaloneEvent(event: event, context: context)
					.contextMenu {
						Button("Go to Message", systemImage: "arrow.right") {
							session.openRoom(room.roomID, eventID: event.eventID)
						}
					}
			}
			if nextBatch != nil, !isLoading {
				ProgressView()
					.frame(maxWidth: .infinity)
					.task { await search(parameters, isContinuing: true) }
			}
		}
		.listStyle(.plain)
		.overlay { status }
		.searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Search messages")
		.navigationTitle("Search")
		.toolbar {
			ToolbarItem(placement: .topBarTrailing) {
				Menu("Options", systemImage: "line.3.horizontal.decrease") {
					Toggle("Sort by time", isOn: $isSortedByTime)
					Picker("Search in", selection: $isLocal) {
						Text("Backend database").tag(true)
						Text("Homeserver").tag(false)
					}
				}
			}
		}
		.task(id: parameters) {
			try? await Task.sleep(for: .milliseconds(500))
			if !Task.isCancelled {
				await search(parameters)
			}
		}
	}

	@ViewBuilder
	private var status: some View {
		if results.isEmpty {
			if isLoading {
				ProgressView()
			} else if let error {
				ContentUnavailableView("Search failed", systemImage: "exclamationmark.magnifyingglass", description: Text(error))
			} else if !parameters.query.isEmpty {
				ContentUnavailableView.search(text: query)
			}
		}
	}

	private func search(_ parameters: Parameters, isContinuing: Bool = false) async {
		guard !parameters.query.isEmpty else {
			results = []
			nextBatch = nil
			error = nil
			return
		}
		isLoading = true
		defer { isLoading = false }
		do {
			let page = try await session.client.searchMessages(
				parameters.query, in: room, isLocal: parameters.isLocal, isSortedByTime: parameters.isSortedByTime,
				nextBatch: isContinuing ? nextBatch : nil
			)
			guard !Task.isCancelled else {
				return
			}
			results = isContinuing ? results + page.events.filter { !results.contains($0) } : page.events
			nextBatch = page.nextBatch
			error = nil
		} catch {
			guard !Task.isCancelled else {
				return
			}
			nextBatch = nil
			if !isContinuing {
				results = []
			}
			self.error = error.localizedDescription
		}
	}
}
