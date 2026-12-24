import Foundation

public enum RoomFilter: Hashable, Sendable {
	case all
	case unread
	case directChats
	case orphans
	case space(String)
}

/// Resolves which rooms belong to which space, including rooms in nested spaces.
struct SpaceGraph {
	private(set) var edges: [String: [SpaceEdge]] = [:]
	private(set) var topLevel: [String] = []
	private var flattened: [String: Set<String>] = [:]
	private var allInSpaces: Set<String>?

	mutating func update(edges newEdges: [String: [SpaceEdge]], topLevel newTopLevel: [String]?) {
		edges.merge(newEdges) { _, new in new }
		if let newTopLevel {
			topLevel = newTopLevel
		}
		flattened = [:]
		allInSpaces = nil
	}

	mutating func rooms(in spaceID: String) -> Set<String> {
		if let cached = flattened[spaceID] {
			return cached
		}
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
		flattened[spaceID] = output
		return output
	}

	mutating func isInAnySpace(_ roomID: String) -> Bool {
		if allInSpaces == nil {
			allInSpaces = topLevel.reduce(into: []) { $0.formUnion(rooms(in: $1)) }
		}
		return allInSpaces?.contains(roomID) ?? false
	}
}
