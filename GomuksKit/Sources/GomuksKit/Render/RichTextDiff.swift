import Foundation

/// Marks the differences between two messages by word, or by block if there's too little in common.
enum RichTextDiff {
	private enum Chunk<Element> {
		case common([Element])
		case changed(removed: [Element], inserted: [Element])
	}

	/// The memory usage of `difference(from:)` is quadratic when there's nothing in common.
	private static let maxComparedElements = 2000
	/// How many added elements to look through to find the new version of a changed one.
	private static let maxLookahead = 8
	/// Messages with fewer words in common are easier to read when the old and new text are separate.
	private static let minSimilarity = 0.25

	static func compare(_ old: RichText, _ new: RichText) -> RichText {
		RichText(blocks: merge(old.blocks, new.blocks)
			?? old.blocks.map { .changed(.removed, $0) } + new.blocks.map { .changed(.inserted, $0) })
	}

	private static func chunks<Element>(
		_ old: [Element], _ new: [Element], by isEqual: (Element, Element) -> Bool
	) -> [Chunk<Element>] {
		let prefix = zip(old, new).prefix { isEqual($0, $1) }.count
		let suffix = zip(old.dropFirst(prefix).reversed(), new.dropFirst(prefix).reversed())
			.prefix { isEqual($0, $1) }.count
		let oldMiddle = Array(old[prefix..<old.count - suffix])
		let newMiddle = Array(new[prefix..<new.count - suffix])
		var output: [Chunk<Element>] = prefix > 0 ? [.common(Array(new.prefix(prefix)))] : []
		if oldMiddle.count + newMiddle.count > maxComparedElements {
			output.append(.changed(removed: oldMiddle, inserted: newMiddle))
		} else if !oldMiddle.isEmpty || !newMiddle.isEmpty {
			output += compareMiddle(oldMiddle, newMiddle, by: isEqual)
		}
		if suffix > 0 {
			output.append(.common(Array(new.suffix(suffix))))
		}
		return output
	}

	private static func compareMiddle<Element>(
		_ old: [Element], _ new: [Element], by isEqual: (Element, Element) -> Bool
	) -> [Chunk<Element>] {
		let difference = new.difference(from: old, by: isEqual)
		var removals = Set<Int>(), insertions = Set<Int>()
		for change in difference {
			switch change {
			case .remove(let offset, _, _): removals.insert(offset)
			case .insert(let offset, _, _): insertions.insert(offset)
			}
		}
		var output: [Chunk<Element>] = []
		var oldIndex = 0, newIndex = 0
		while oldIndex < old.count || newIndex < new.count {
			let oldStart = oldIndex, newStart = newIndex
			while removals.contains(oldIndex) { oldIndex += 1 }
			while insertions.contains(newIndex) { newIndex += 1 }
			if oldIndex > oldStart || newIndex > newStart {
				output.append(.changed(
					removed: Array(old[oldStart..<oldIndex]), inserted: Array(new[newStart..<newIndex])
				))
			}
			let commonStart = newIndex
			while newIndex < new.count, !removals.contains(oldIndex), !insertions.contains(newIndex) {
				oldIndex += 1
				newIndex += 1
			}
			if newIndex > commonStart {
				output.append(.common(Array(new[commonStart..<newIndex])))
			}
		}
		return output
	}

	/// Returns nil if nothing could be matched.
	private static func merge<Element: Equatable>(
		_ old: [Element], _ new: [Element],
		mark: (Element, TextChange) -> Element, mergeElement: (Element, Element) -> Element?
	) -> [Element]? {
		var output: [Element] = []
		var hasMatches = old.isEmpty && new.isEmpty
		for chunk in chunks(old, new, by: ==) {
			switch chunk {
			case .common(let elements):
				output += elements
				hasMatches = true
			case .changed(let removed, var inserted):
				for element in removed {
					var match: (index: Int, merged: Element)?
					for (index, candidate) in inserted.prefix(maxLookahead).enumerated() where match == nil {
						match = mergeElement(element, candidate).map { (index, $0) }
					}
					if let (index, merged) = match {
						output += inserted.prefix(index).map { mark($0, .inserted) } + [merged]
						inserted.removeFirst(index + 1)
						hasMatches = true
					} else {
						output.append(mark(element, .removed))
					}
				}
				output += inserted.map { mark($0, .inserted) }
			}
		}
		return hasMatches ? output : nil
	}

	private static func merge(_ old: [RichBlock], _ new: [RichBlock]) -> [RichBlock]? {
		merge(old, new, mark: { .changed($1, $0) }, mergeElement: merge)
	}

	private static func merge(_ old: RichBlock, _ new: RichBlock) -> RichBlock? {
		switch (old, new) {
		case (.paragraph(let old), .paragraph(let new)):
			return merge(old, new).map(RichBlock.paragraph)
		case (.heading(let oldLevel, let old), .heading(let level, let new)) where oldLevel == level:
			return merge(old, new).map { .heading(level, $0) }
		case (.quote(let old), .quote(let new)):
			return merge(old, new).map(RichBlock.quote)
		case (.list(let old), .list(let new)):
			return merge(old, new, mark: mark, mergeElement: merge).map(RichBlock.list)
		case (.code(let old), .code(let new)):
			return merge(old, new).map(RichBlock.code)
		case (.table(let old), .table(let new)):
			return merge(old, new, mark: mark, mergeElement: merge).map(RichBlock.table)
		case (.details(_, let oldSummary, let old), .details(let index, let newSummary, let new)):
			let summary = merge(oldSummary, newSummary)
			let content = merge(old, new)
			guard summary != nil || content != nil else {
				return nil
			}
			return .details(
				index: index,
				summary: summary ?? mark(oldSummary, .removed) + mark(newSummary, .inserted),
				content: content ?? old.map { .changed(.removed, $0) } + new.map { .changed(.inserted, $0) }
			)
		default:
			return nil
		}
	}

	private static func mark(_ item: ListItem, _ change: TextChange) -> ListItem {
		ListItem(number: item.number, isChecked: item.isChecked, content: item.content.map { .changed(change, $0) })
	}

	private static func merge(_ old: ListItem, _ new: ListItem) -> ListItem? {
		guard old.isChecked == new.isChecked, (old.number == nil) == (new.number == nil) else {
			return nil
		}
		return merge(old.content, new.content).map {
			ListItem(number: new.number, isChecked: new.isChecked, content: $0)
		}
	}

	private static func mark(_ row: [TableCell], _ change: TextChange) -> [TableCell] {
		row.map { TableCell(isHeader: $0.isHeader, content: mark($0.content, change)) }
	}

	private static func merge(_ old: [TableCell], _ new: [TableCell]) -> [TableCell]? {
		guard old.count == new.count else {
			return nil
		}
		let cells = zip(old, new).map { merge($0.content, $1.content) }
		guard cells.contains(where: { $0 != nil }) else {
			return nil
		}
		return zip(cells, zip(old, new)).map { merged, cells in
			TableCell(
				isHeader: cells.1.isHeader,
				content: merged ?? mark(cells.0.content, .removed) + mark(cells.1.content, .inserted)
			)
		}
	}

	private static func mark(_ content: [Inline], _ change: TextChange) -> [Inline] {
		content.map { $0.marked(change) }
	}

	private static func merge(_ old: [Inline], _ new: [Inline]) -> [Inline]? {
		mergeWords(
			old.flatMap(\.words), new.flatMap(\.words),
			by: { $0.withoutSpoilerIndex == $1.withoutSpoilerIndex }, text: \.plaintext, mark: { $0.marked($1) }
		)?.reduce(into: []) { output, word in
			if case .text(let text, let style) = word, case .text(let previous, style)? = output.last {
				output[output.count - 1] = .text(previous + text, style)
			} else {
				output.append(word)
			}
		}
	}

	private static func merge(_ old: [CodeToken], _ new: [CodeToken]) -> [CodeToken]? {
		func words(_ tokens: [CodeToken]) -> [CodeToken] {
			tokens.flatMap { token in token.text.diffWords.map { CodeToken(text: $0, kind: token.kind) } }
		}
		return mergeWords(
			words(old), words(new), by: { $0.text == $1.text }, text: \.text,
			mark: { CodeToken(text: $0.text, kind: $0.kind, change: $1) }
		)?.reduce(into: []) { output, word in
			if let last = output.last, last.kind == word.kind, last.change == word.change {
				output[output.count - 1] = CodeToken(text: last.text + word.text, kind: word.kind, change: word.change)
			} else {
				output.append(word)
			}
		}
	}

	private static func mergeWords<Word>(
		_ old: [Word], _ new: [Word], by isEqual: (Word, Word) -> Bool,
		text: (Word) -> String, mark: (Word, TextChange) -> Word
	) -> [Word]? {
		func length(_ words: [Word]) -> Int {
			words.reduce(0) { $0 + text($1).count { !$0.isWhitespace } }
		}
		let chunks = chunks(old, new, by: isEqual)
		let commonLength = chunks.reduce(0) { sum, chunk in
			if case .common(let words) = chunk { sum + length(words) } else { sum }
		}
		guard Double(commonLength) >= Double(max(length(old), length(new))) * minSimilarity else {
			return nil
		}
		return joinChanges(chunks) { text($0).allSatisfy { $0.isWhitespace && !$0.isNewline } }.flatMap { chunk in
			switch chunk {
			case .common(let words): words
			case .changed(let removed, let inserted):
				removed.map { mark($0, .removed) } + inserted.map { mark($0, .inserted) }
			}
		}
	}

	/// Replacing multiple consecutive words should be a single change even though the spaces between them are the same.
	private static func joinChanges<Word>(_ chunks: [Chunk<Word>], isSpace: (Word) -> Bool) -> [Chunk<Word>] {
		var output: [Chunk<Word>] = []
		for chunk in chunks {
			if case .changed(let removed, let inserted) = chunk, output.count >= 2,
				case .common(let spaces) = output[output.count - 1], spaces.allSatisfy(isSpace),
				case .changed(let previousRemoved, let previousInserted) = output[output.count - 2] {
				output.removeLast(2)
				output.append(.changed(
					removed: previousRemoved + spaces + removed, inserted: previousInserted + spaces + inserted
				))
			} else {
				output.append(chunk)
			}
		}
		return output
	}
}

extension Inline {
	fileprivate var words: [Inline] {
		guard case .text(let text, let style) = self else {
			return [self]
		}
		// Mentions would look like multiple mentions if only a part of the name was marked.
		return style.isPill ? [self] : text.diffWords.map { .text($0, style) }
	}

	fileprivate var plaintext: String {
		switch self {
		case .text(let text, _), .math(let text, _): text
		case .image(let image, _): image.alt
		}
	}

	/// Adding a spoiler changes the indexes of the ones after it.
	fileprivate var withoutSpoilerIndex: Inline {
		withStyle { $0.spoiler = $0.spoiler.map { _ in 0 } }
	}

	fileprivate func marked(_ change: TextChange) -> Inline {
		withStyle { $0.change = change }
	}

	private func withStyle(_ update: (inout TextStyle) -> Void) -> Inline {
		var style = style
		update(&style)
		return switch self {
		case .text(let text, _): .text(text, style)
		case .image(let image, _): .image(image, style)
		case .math(let source, _): .math(source, style)
		}
	}
}

extension String {
	/// Words as defined by the language, with everything between them split into individual characters.
	fileprivate var diffWords: [String] {
		var output: [String] = []
		var end = startIndex
		enumerateSubstrings(in: startIndex..., options: [.byWords, .substringNotRequired]) { _, range, _, _ in
			output += self[end..<range.lowerBound].map(String.init)
			output.append(String(self[range]))
			end = range.upperBound
		}
		return output + self[end...].map(String.init)
	}
}
