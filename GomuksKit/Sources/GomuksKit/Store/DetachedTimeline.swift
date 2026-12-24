import Observation

/// Messages around an event that's older than the loaded part of the live timeline.
///
/// This is never merged with the live timeline: it's paginated separately and dropped after reaching the newest message.
@MainActor @Observable
public final class DetachedTimeline {
	public private(set) var rowIDs: [EventRowID]
	var olderToken: String?
	var newerToken: String?
	@ObservationIgnored var isLoadingOlder = false
	@ObservationIgnored var isLoadingNewer = false

	public var hasOlder: Bool { olderToken != nil }

	init(rowIDs: [EventRowID], olderToken: String?, newerToken: String?) {
		self.rowIDs = []
		self.olderToken = olderToken
		self.newerToken = newerToken
		append(rowIDs)
	}

	func prepend(_ older: [EventRowID]) {
		rowIDs = unknown(older) + rowIDs
	}

	func append(_ newer: [EventRowID]) {
		rowIDs += unknown(newer)
	}

	private func unknown(_ new: [EventRowID]) -> [EventRowID] {
		var known = Set(rowIDs)
		return new.filter { known.insert($0).inserted }
	}
}
