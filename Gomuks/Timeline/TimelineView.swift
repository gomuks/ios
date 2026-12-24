import GomuksKit
import SwiftUI

/// A bottom-anchored list of events.
///
/// The collection view is flipped upside down, so that the newest message is at the start of the scroll view.
/// That way loading older messages doesn't affect the scroll position.
struct TimelineView: UIViewRepresentable {
	let items: [TimelineItem]
	let context: RoomContext
	let insets: EdgeInsets
	let isLoading: Bool
	var showsReceipts = true
	let onReachStart: () -> Void

	@Environment(Session.self) private var session

	func makeCoordinator() -> Coordinator {
		Coordinator(session: session, context: context)
	}

	func makeUIView(context: Context) -> UIView {
		context.coordinator.makeView()
	}

	func updateUIView(_ view: UIView, context: Context) {
		let coordinator = context.coordinator
		coordinator.onReachStart = onReachStart
		coordinator.showsReceipts = showsReceipts
		coordinator.update(insets: insets, animated: context.transaction.animation != nil)
		coordinator.update(items: items, isLoading: isLoading)
		coordinator.handleScrollRequest(self.context.scrollRequest, target: self.context.highlightedEvent)
	}

	@MainActor
	final class Coordinator: NSObject, UICollectionViewDelegate {
		enum ItemID: Hashable {
			case event(EventRowID)
			case loadingIndicator
		}

		private let session: Session
		private let context: RoomContext
		private let container = UIView()
		private var collectionView: UICollectionView!
		private var dataSource: UICollectionViewDiffableDataSource<Int, ItemID>!
		private var items: [EventRowID: TimelineItem] = [:]
		private var insets = EdgeInsets()
		private var handledScrollRequest = 0
		var onReachStart: () -> Void = {}
		var showsReceipts = true

		private static let flippedReplyIcon = UIImage(systemName: "arrowshape.turn.up.left.fill").map { icon in
			UIGraphicsImageRenderer(size: icon.size).image { renderer in
				renderer.cgContext.concatenate(CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: icon.size.height))
				icon.withTintColor(.white).draw(at: .zero)
			}.withRenderingMode(.alwaysOriginal)
		}

		private static let flipped = CGAffineTransform(scaleX: 1, y: -1)

		init(session: Session, context: RoomContext) {
			self.session = session
			self.context = context
			handledScrollRequest = context.scrollRequest
		}

		func makeView() -> UIView {
			var configuration = UICollectionLayoutListConfiguration(appearance: .plain)
			configuration.showsSeparators = false
			configuration.backgroundColor = .clear
			configuration.trailingSwipeActionsConfigurationProvider = { [weak self] in self?.swipeActions(at: $0) }
			let layout = UICollectionViewCompositionalLayout.list(using: configuration)
			collectionView = UICollectionView(frame: .zero, collectionViewLayout: layout)
			collectionView.transform = Self.flipped
			collectionView.backgroundColor = .clear
			collectionView.contentInsetAdjustmentBehavior = .never
			collectionView.scrollsToTop = false
			// The system's blur is drawn over the entire view if the scroll view is flipped.
			for effect in [
				collectionView.topEdgeEffect, collectionView.bottomEdgeEffect, collectionView.leftEdgeEffect,
				collectionView.rightEdgeEffect,
			] {
				effect.isHidden = true
			}
			collectionView.keyboardDismissMode = .interactive
			collectionView.allowsSelection = false
			collectionView.delegate = self
			collectionView.accessibilityIdentifier = "timeline"

			let registration = UICollectionView.CellRegistration<StableCell, ItemID> { [weak self] cell, _, id in
				self?.configure(cell, id)
			}
			dataSource = UICollectionViewDiffableDataSource(collectionView: collectionView) { view, indexPath, id in
				view.dequeueConfiguredReusableCell(using: registration, for: indexPath, item: id)
			}
			collectionView.frame = container.bounds
			collectionView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
			container.addSubview(collectionView)
			return container
		}

		private func configure(_ cell: StableCell, _ id: ItemID) {
			switch id {
			case .loadingIndicator:
				cell.contentConfiguration = UIHostingConfiguration {
					ProgressView().frame(maxWidth: .infinity).padding().scaleEffect(y: -1)
				}
			case .event(let rowID):
				guard let item = items[rowID] else {
					return
				}
				cell.contentConfiguration = UIHostingConfiguration {
					EventRow(item: item, context: context, showsReceipts: showsReceipts)
						.environment(session)
						.environment(session.client)
						.scaleEffect(y: -1)
						// Reused cells would otherwise keep state from the previous message, such as revealed images.
						.id(id)
				}
				.margins(.vertical, 0)
				.margins(.horizontal, 12)
				.minSize(width: 0, height: 0)
			}
			cell.backgroundConfiguration = .clear()
		}

		// MARK: Updates

		func update(insets: EdgeInsets, animated: Bool) {
			guard insets != self.insets else {
				return
			}
			let isAtBottom = isAtBottom
			let delta = insets.bottom - self.insets.bottom
			self.insets = insets
			let apply = { [self] in
				let offset = collectionView.contentOffset
				let contentInset = UIEdgeInsets(top: insets.bottom + 4, left: 0, bottom: insets.top + 4, right: 0)
				collectionView.contentInset = contentInset
				collectionView.verticalScrollIndicatorInsets = contentInset
				if isAtBottom {
					collectionView.contentOffset.y = -contentInset.top
				} else {
					collectionView.contentOffset.y = offset.y - delta
				}
			}
			if animated {
				UIView.animate(withDuration: 0.25, animations: apply)
			} else {
				apply()
			}
		}

		func update(items newItems: [TimelineItem], isLoading: Bool) {
			let previous = items
			items = Dictionary(uniqueKeysWithValues: newItems.map { ($0.id, $0) })
			var snapshot = NSDiffableDataSourceSnapshot<Int, ItemID>()
			snapshot.appendSections([0])
			snapshot.appendItems(newItems.reversed().map { .event($0.id) })
			if isLoading {
				snapshot.appendItems([.loadingIndicator])
			}
			let changed = newItems.filter { item in
				previous[item.id].map { !item.isDisplayedLike($0) } ?? false
			}
			let current = dataSource.snapshot()
			guard !changed.isEmpty || current.itemIdentifiers != snapshot.itemIdentifiers else {
				return
			}
			snapshot.reconfigureItems(changed.map { .event($0.id) })

			let isNewMessage = !previous.isEmpty && newItems.last.map { previous[$0.id] == nil } ?? false
			if isAtBottom {
				dataSource.apply(snapshot, animatingDifferences: isNewMessage && collectionView.window != nil)
			} else {
				applyKeepingPosition(snapshot)
			}
			Task { redrawVisibleCells() }
		}

		/// Content added to an existing cell stays invisible until the next layout pass if the cell grew,
		/// as SwiftUI only draws the part that was visible before the update.
		private func redrawVisibleCells() {
			for cell in collectionView.visibleCells {
				cell.contentView.setNeedsLayout()
				cell.contentView.layoutIfNeeded()
			}
		}

		/// Cells can be stuck with an estimated height if they're skipped over while scrolling to an event.
		private func remeasureVisibleCells() {
			var snapshot = dataSource.snapshot()
			snapshot.reconfigureItems(collectionView.indexPathsForVisibleItems.compactMap(dataSource.itemIdentifier))
			applyKeepingPosition(snapshot)
			redrawVisibleCells()
		}

		private func applyKeepingPosition(_ snapshot: NSDiffableDataSourceSnapshot<Int, ItemID>) {
			let top = collectionView.contentOffset.y + collectionView.contentInset.top
			let anchor = collectionView.indexPathsForVisibleItems.sorted().first { indexPath in
				(collectionView.layoutAttributesForItem(at: indexPath)?.frame.minY ?? 0) >= top
			}
			let anchorID = anchor.flatMap(dataSource.itemIdentifier)
			let oldPosition = anchorID.flatMap(visiblePosition)
			dataSource.apply(snapshot, animatingDifferences: false)
			// Setting the offset can reveal cells whose heights aren't known yet, so one correction may not be enough.
			for _ in 0..<3 {
				collectionView.layoutIfNeeded()
				guard let oldPosition, let position = anchorID.flatMap(visiblePosition), abs(position - oldPosition) >= 1 else {
					return
				}
				collectionView.contentOffset.y += position - oldPosition
			}
		}

		private func visiblePosition(of id: ItemID) -> Double? {
			dataSource.indexPath(for: id)
				.flatMap { collectionView.layoutAttributesForItem(at: $0) }
				.map { $0.frame.minY - collectionView.contentOffset.y }
		}

		private var isAtBottom: Bool {
			collectionView.contentOffset.y <= -collectionView.contentInset.top + 40
		}

		func handleScrollRequest(_ request: Int, target: String?) {
			guard request != handledScrollRequest else {
				return
			}
			handledScrollRequest = request
			if let target {
				guard let item = items.values.first(where: { $0.receiptEventIDs.contains(target) }),
					let indexPath = dataSource.indexPath(for: .event(item.id))
				else {
					return
				}
				// Cell heights are only estimates until they've been displayed, so one jump may not be enough.
				collectionView.scrollToItem(at: indexPath, at: .centeredVertically, animated: false)
				collectionView.layoutIfNeeded()
				collectionView.scrollToItem(at: indexPath, at: .centeredVertically, animated: false)
				Task { remeasureVisibleCells() }
			} else {
				collectionView.setContentOffset(CGPoint(x: 0, y: -collectionView.contentInset.top), animated: true)
			}
		}

		// MARK: Delegate

		func scrollViewDidScroll(_ scrollView: UIScrollView) {
			if context.isAtBottom != isAtBottom {
				let isAtBottom = isAtBottom
				Task { context.isAtBottom = isAtBottom }
			}
		}

		func collectionView(
			_ collectionView: UICollectionView, willDisplay cell: UICollectionViewCell, forItemAt indexPath: IndexPath
		) {
			if indexPath.item >= items.count - 10 {
				let onReachStart = onReachStart
				Task { onReachStart() }
			}
		}

		private func item(at indexPath: IndexPath) -> TimelineItem? {
			guard case .event(let rowID)? = dataSource.itemIdentifier(for: indexPath) else {
				return nil
			}
			return items[rowID]
		}

		private func swipeActions(at indexPath: IndexPath) -> UISwipeActionsConfiguration? {
			guard let item = item(at: indexPath), EventMenu(item, context, session).canReply else {
				return nil
			}
			let action = UIContextualAction(style: .normal, title: nil) { [context] _, _, completion in
				context.reply(to: item.event)
				completion(true)
			}
			action.image = Self.flippedReplyIcon
			action.accessibilityLabel = "Reply"
			action.backgroundColor = .tintColor
			return UISwipeActionsConfiguration(actions: [action])
		}

		func collectionView(
			_ collectionView: UICollectionView, contextMenuConfigurationForItemsAt indexPaths: [IndexPath], point: CGPoint
		) -> UIContextMenuConfiguration? {
			guard let indexPath = indexPaths.first, let item = item(at: indexPath) else {
				return nil
			}
			return UIContextMenuConfiguration(identifier: indexPath as NSIndexPath, previewProvider: nil) { [context, session] _ in
				EventMenu(item, context, session).build()
			}
		}

		func collectionView(
			_ collectionView: UICollectionView, contextMenuConfiguration configuration: UIContextMenuConfiguration,
			highlightPreviewForItemAt indexPath: IndexPath
		) -> UITargetedPreview? {
			targetedPreview(indexPath)
		}

		func collectionView(
			_ collectionView: UICollectionView, contextMenuConfiguration configuration: UIContextMenuConfiguration,
			dismissalPreviewForItemAt indexPath: IndexPath
		) -> UITargetedPreview? {
			targetedPreview(indexPath)
		}

		/// Creates a preview outside of the flipped view, as it would be displayed upside down otherwise.
		private func targetedPreview(_ indexPath: IndexPath) -> UITargetedPreview? {
			guard let cell = collectionView.cellForItem(at: indexPath), container.window != nil else {
				return nil
			}
			let frame = container.convert(cell.bounds, from: cell)
			let visible = frame.inset(by: UIEdgeInsets(top: -1, left: 4, bottom: -1, right: 4))
			let snapshot = UIGraphicsImageRenderer(bounds: visible).image { _ in
				container.drawHierarchy(in: container.bounds, afterScreenUpdates: false)
			}
			let view = UIImageView(image: snapshot)
			view.frame.size = visible.size
			let parameters = UIPreviewParameters()
			parameters.backgroundColor = .systemBackground
			parameters.visiblePath = UIBezierPath(roundedRect: view.bounds, cornerRadius: 16)
			let target = UIPreviewTarget(container: container, center: CGPoint(x: visible.midX, y: visible.midY))
			return UITargetedPreview(view: view, parameters: parameters, target: target)
		}
	}

	/// SwiftUI content can be measured slightly differently on each layout pass due to pixel rounding,
	/// which would make the collection view get stuck in a layout loop.
	private final class StableCell: UICollectionViewListCell {
		/// Rows would otherwise grow and shrink while scrolling past the edges of the screen.
		override var safeAreaInsets: UIEdgeInsets { .zero }

		override func preferredLayoutAttributesFitting(
			_ attributes: UICollectionViewLayoutAttributes
		) -> UICollectionViewLayoutAttributes {
			let preferred = super.preferredLayoutAttributesFitting(attributes)
			if abs(preferred.size.height - attributes.size.height) < 1 {
				preferred.size.height = attributes.size.height
			}
			return preferred
		}
	}
}
