import Foundation

struct RoomListOrder: Sendable {
	let alphabetical: Bool
	let pinFavorites: Bool
	let pinLowPriority: Bool

	func areInOrder(_ left: RoomListEntry, _ right: RoomListEntry) -> Bool {
		if pinLowPriority, left.isLowPriority != right.isLowPriority {
			return right.isLowPriority
		}
		if pinFavorites, left.favoriteOrder != right.favoriteOrder {
			return (left.favoriteOrder ?? .infinity) < (right.favoriteOrder ?? .infinity)
		}
		if alphabetical {
			let order = left.name.localizedStandardCompare(right.name)
			return order == .orderedSame ? left.roomID < right.roomID : order == .orderedAscending
		}
		if left.sortingTimestamp != right.sortingTimestamp {
			return left.sortingTimestamp > right.sortingTimestamp
		}
		return left.roomID > right.roomID
	}
}

/// Everything derived from the full list of rooms, which is too slow to compute on the main thread with many rooms.
struct RoomListSnapshot: Sendable {
	let rooms: [RoomListEntry]
	let isChanged: Bool
	let unreadCounts: [RoomFilter: UnreadCounts]

	init(entries: [String: RoomListEntry], spaces: SpaceGraph, order: RoomListOrder, previous: [RoomListEntry]) {
		rooms = entries.values.sorted(by: order.areInOrder)
		isChanged = rooms != previous
		let unread = rooms.filter(\.hasUnreads)
		let filters = [.all, .unread, .directChats, .orphans] + spaces.edges.keys.map(RoomFilter.space)
		var counts: [RoomFilter: UnreadCounts] = [:]
		for filter in filters {
			let total = unread.filter(spaces.predicate(for: filter)).reduce(into: UnreadCounts()) { $0.add($1) }
			if total != UnreadCounts() {
				counts[filter] = total
			}
		}
		unreadCounts = counts
	}
}
