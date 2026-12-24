import Foundation

public enum RoomFilter: Hashable, Sendable {
	case all
	case unread
	case directChats
	case orphans
	case space(String)
}

/// Resolves which rooms belong to which space, including rooms in nested spaces.
struct SpaceGraph: Sendable {
	private(set) var edges: [String: [SpaceEdge]] = [:]
	private(set) var topLevel: [String] = []
	private var flattened: [String: Set<String>] = [:]
	private var allInSpaces: Set<String> = []

	mutating func update(edges newEdges: [String: [SpaceEdge]], topLevel newTopLevel: [String]?) {
		edges.merge(newEdges) { _, new in new }
		if let newTopLevel {
			topLevel = newTopLevel
		}
		flattened = Dictionary(uniqueKeysWithValues: edges.keys.map { ($0, flatten($0)) })
		allInSpaces = topLevel.reduce(into: []) { $0.formUnion(rooms(in: $1)) }
	}

	private func flatten(_ spaceID: String) -> Set<String> {
		var visited: Set<String> = []
		var output: Set<String> = []
		var queue = [spaceID]
		while let current = queue.popLast() {
			guard visited.insert(current).inserted else {
				continue
			}
			for edge in edges[current] ?? [] {
				if edges[edge.childID] != nil {
					queue.append(edge.childID)
				} else {
					output.insert(edge.childID)
				}
			}
		}
		return output
	}

	func rooms(in spaceID: String) -> Set<String> {
		flattened[spaceID] ?? []
	}

	func predicate(for filter: RoomFilter) -> (RoomListEntry) -> Bool {
		switch filter {
		case .all:
			return { _ in true }
		case .unread:
			return { $0.hasUnreads }
		case .directChats:
			return { $0.dmUserID != nil }
		case .orphans:
			return { $0.dmUserID == nil && !allInSpaces.contains($0.roomID) }
		case .space(let id):
			let rooms = rooms(in: id)
			return { rooms.contains($0.roomID) }
		}
	}
}
