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
	/// False if there are newer messages that haven't been loaded.
	var isLive = true
	/// Whether older messages should only be loaded after tapping a button.
	var isPaused = false
	var showsReceipts = true
	var usesBubbles = false
	let onReachStart: () -> Void
	var onReachEnd: () -> Void = {}
	var onContinue: () -> Void = {}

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
		coordinator.onReachEnd = onReachEnd
		coordinator.onContinue = onContinue
		coordinator.isPaused = isPaused
		coordinator.showsReceipts = showsReceipts
		let theme = context.environment.theme
		view.tintColor = UIColor(theme.accent)
		coordinator.background = theme.background.map { UIColor($0) } ?? .systemBackground
		coordinator.update(insets: insets, animated: context.transaction.animation != nil)
		coordinator.prepareJump(self.context.scrollRequest)
		let hasSwitched = coordinator.update(
			items: items, isLoading: isLoading, isLive: isLive, usesBubbles: usesBubbles
		)
		coordinator.handleScrollRequest(
			self.context.scrollRequest, target: self.context.highlightedEvent, hasSwitched: hasSwitched
		)
	}

	@MainActor
	final class Coordinator: NSObject, UICollectionViewDelegate, UIGestureRecognizerDelegate {
		enum ItemID: Hashable {
			case event(EventRowID)
			case loadingOlder
			case loadOlderButton
			case loadingNewer
		}

		private struct MenuSnapshot {
			let image: UIImage
			/// The part of the cell that's included in the image.
			let rect: CGRect
			/// Which side of the message has empty space for the reaction bar.
			let barEdge: ReactionBar.Edge?

			/// The area of the preview in the coordinates of the message.
			var previewBounds: CGRect {
				let space = ReactionBar.height + ReactionBar.spacing
				return CGRect(origin: .zero, size: rect.size).inset(
					by: UIEdgeInsets(top: barEdge == .top ? -space : 0, left: 0, bottom: barEdge == .bottom ? -space : 0, right: 0)
				)
			}
		}

		private let session: Session
		private let context: RoomContext
		private let container = UIView()
		private let layout = TimelineLayout()
		private var collectionView: FlippedCollectionView!
		private var dataSource: UICollectionViewDiffableDataSource<Int, ItemID>!
		private var items: [EventRowID: TimelineItem] = [:]
		private var insets = EdgeInsets()
		private var isLive = true
		private var handledScrollRequest = 0
		private var menuSnapshots: [EventRowID: MenuSnapshot] = [:]
		private let menuPreviews = NSHashTable<UIView>.weakObjects()
		/// The message that's displayed as the preview of a context menu instead of in the timeline.
		private var liftedEvent: EventRowID?
		private var liftCount = 0
		private var reactionBar: ReactionBarOverlay?
		private var isClosingMenu = false
		/// Whether the keyboard was closed by the context menu, or something was added to the composer from it.
		private var hasMovedDuringMenu = false
		private var hover: TimelineHover?
		private var resize: TimelineResize?
		private var jump: TimelineJump?
		private let creationTime = ContinuousClock.now
		private var activeSwipe: (item: TimelineItem, state: ReplySwipe)?
		var onReachStart: () -> Void = {}
		var onReachEnd: () -> Void = {}
		var onContinue: () -> Void = {}
		var isPaused = false
		var showsReceipts = true
		var background = UIColor.systemBackground
		private var usesBubbles = false

		private static let flipped = CGAffineTransform(scaleX: 1, y: -1)

		init(session: Session, context: RoomContext) {
			self.session = session
			self.context = context
			handledScrollRequest = context.scrollRequest
		}

		func makeView() -> UIView {
			collectionView = FlippedCollectionView(frame: .zero, collectionViewLayout: layout)
			collectionView.transform = Self.flipped
			collectionView.backgroundColor = .clear
			collectionView.contentInsetAdjustmentBehavior = .never
			// The insets already include the safe area, which would otherwise be added a second time.
			collectionView.automaticallyAdjustsScrollIndicatorInsets = false
			collectionView.scrollsToTop = false
			// The system's blur is drawn over the entire view if the scroll view is flipped.
			for effect in [
				collectionView.topEdgeEffect, collectionView.bottomEdgeEffect, collectionView.leftEdgeEffect,
				collectionView.rightEdgeEffect,
			] {
				effect.isHidden = true
			}
			collectionView.keyboardDismissMode = Platform.isMac ? .none : .interactive
			collectionView.alwaysBounceVertical = true
			collectionView.allowsSelection = false
			collectionView.delegate = self
			collectionView.accessibilityIdentifier = "timeline"
			if !Platform.isMac {
				let swipeRecognizer = UIPanGestureRecognizer(target: self, action: #selector(handleSwipe))
				swipeRecognizer.delegate = self
				collectionView.addGestureRecognizer(swipeRecognizer)
			}

			// Cells can't be shared between the different types of content, as replacing the content view is very slow.
			let eventCell = UICollectionView.CellRegistration<StableCell, EventRowID> { [weak self] cell, _, id in
				self?.configure(cell, id)
			}
			let loadingCell = UICollectionView.CellRegistration<StableCell, ItemID> { cell, _, _ in
				cell.contentConfiguration = UIHostingConfiguration {
					ProgressView().frame(maxWidth: .infinity).padding().scaleEffect(y: -1)
				}
				cell.backgroundConfiguration = .clear()
			}
			let buttonCell = UICollectionView.CellRegistration<StableCell, ItemID> { [weak self] cell, _, _ in
				cell.contentConfiguration = UIHostingConfiguration {
					Button("Load older messages") { self?.onContinue() }
						.buttonStyle(.bordered)
						.frame(maxWidth: .infinity)
						.padding()
						.scaleEffect(y: -1)
				}
				cell.backgroundConfiguration = .clear()
			}
			dataSource = UICollectionViewDiffableDataSource(collectionView: collectionView) { view, indexPath, id in
				switch id {
				case .event(let rowID):
					view.dequeueConfiguredReusableCell(using: eventCell, for: indexPath, item: rowID)
				case .loadingOlder, .loadingNewer:
					view.dequeueConfiguredReusableCell(using: loadingCell, for: indexPath, item: id)
				case .loadOlderButton:
					view.dequeueConfiguredReusableCell(using: buttonCell, for: indexPath, item: id)
				}
			}
			collectionView.frame = container.bounds
			collectionView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
			container.addSubview(collectionView)
			// On Macs, the interaction added along with the data source prevents `FileDropTarget`
			// from receiving anything that's dropped on the timeline.
			for interaction in collectionView.interactions where interaction is UIDropInteraction {
				collectionView.removeInteraction(interaction)
			}
			context.displayedItems = { [weak self] in self?.displayedItems ?? [] }
			if Platform.isMac {
				hover = TimelineHover(in: container) { [weak self] location in
					guard let self else {
						return nil
					}
					let indexPath = collectionView.indexPathForItem(at: container.convert(location, to: collectionView))
					return indexPath.flatMap(hoverTarget)
				} targetForID: { [weak self] id in
					self?.dataSource.indexPath(for: .event(id)).flatMap { self?.hoverTarget($0) }
				}
			}
			return container
		}

		private func configure(_ cell: StableCell, _ id: EventRowID) {
			guard let item = items[id] else {
				return
			}
			cell.onResize = { [weak self] change in
				if self?.context.resizingItem == id {
					self?.handleResize(id, by: change)
				}
			}
			cell.liftedRect = id == liftedEvent ? menuSnapshots[id]?.rect : nil
			cell.contentConfiguration = UIHostingConfiguration { [swipe = cell.swipe] in
				EventRow(
					item: item, context: context, showsReceipts: showsReceipts, usesBubbles: usesBubbles, swipe: swipe
				)
					.accessibilityActions {
						if EventMenu(item, context, session).canReply {
							Button("Reply") { [context] in context.reply(to: item.event) }
						}
					}
					.modifier(Themed(roomID: context.room.roomID, isTimeline: true))
					.environment(session)
					.environment(session.client)
					.scaleEffect(y: -1)
					// Reused cells would otherwise keep state from the previous message, such as revealed images.
					.id(id)
			}
			.margins(.vertical, 0)
			.margins(.horizontal, 12)
			.minSize(width: 0, height: 0)
			cell.backgroundConfiguration = .clear()
		}

		private func hoverTarget(_ indexPath: IndexPath) -> TimelineHover.Target? {
			guard let item = item(at: indexPath), let cell = collectionView.cellForItem(at: indexPath) else {
				return nil
			}
			let visible = container.bounds.inset(
				by: UIEdgeInsets(top: insets.top, left: 0, bottom: insets.bottom, right: 0)
			)
			return TimelineHover.Target(
				id: item.id, row: container.convert(cell.bounds, from: cell), visibleArea: visible,
				isMirrored: usesBubbles && item.event.sender == session.client.userID,
				menu: EventMenu(item, context, session)
			)
		}

		private func handleResize(_ id: EventRowID, by change: Double) {
			context.resizingItem = nil
			guard let indexPath = dataSource.indexPath(for: .event(id)) else {
				return
			}
			layout.heightChange = change
			resize?.removeSnapshots()
			let resize = TimelineResize(of: indexPath, by: change, in: collectionView)
			self.resize = resize
			let cells = collectionView.visibleCells.compactMap { $0 as? StableCell }
			for cell in cells {
				cell.isAnimated = false
			}
			collectionView.onLayout = {
				resize.animate()
				for cell in cells {
					cell.isAnimated = true
				}
			}
		}

		// MARK: Updates

		func update(insets: EdgeInsets, animated: Bool) {
			guard insets != self.insets else {
				return
			}
			let isAtBottom = isAtBottom
			let delta = insets.bottom - self.insets.bottom
			hasMovedDuringMenu = liftedEvent != nil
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
				// SwiftUI animations can't be used here, as they override the keyboard's animation if both are running.
				UIView.animate(
					springDuration: Animation.keyboardDuration, bounce: 0, options: .allowUserInteraction, animations: apply
				)
			} else {
				apply()
			}
		}

		/// Returns whether the view was switched between live and detached timelines.
		func update(items allItems: [TimelineItem], isLoading: Bool, isLive: Bool, usesBubbles: Bool) -> Bool {
			// Diffable data sources crash if there are duplicates.
			var knownIDs: Set<EventRowID> = []
			let newItems = allItems.filter { knownIDs.insert($0.id).inserted }
			let hasNewLayout = usesBubbles != self.usesBubbles
			self.usesBubbles = usesBubbles
			let hasSwitched = isLive != self.isLive
			self.isLive = isLive
			if isLoading || !isLive {
				Task { loadVisibleEdges() }
			}
			let previous = items
			items = Dictionary(uniqueKeysWithValues: newItems.map { ($0.id, $0) })
			var snapshot = NSDiffableDataSourceSnapshot<Int, ItemID>()
			snapshot.appendSections([0])
			if !isLive {
				snapshot.appendItems([.loadingNewer])
			}
			snapshot.appendItems(newItems.reversed().map { .event($0.id) })
			if isLoading {
				snapshot.appendItems([isPaused ? .loadOlderButton : .loadingOlder])
			}
			if let hover {
				Task { hover.refresh(reload: true) }
			}
			let changed = newItems.filter { item in
				previous[item.id].map { hasNewLayout || !item.isDisplayedLike($0) } ?? false
			}
			let current = dataSource.snapshot()
			guard !changed.isEmpty || current.itemIdentifiers != snapshot.itemIdentifiers else {
				return hasSwitched
			}
			snapshot.reconfigureItems(changed.map { .event($0.id) })
			stopClosingMenu()

			let isNewMessage = !previous.isEmpty && newItems.last.map { previous[$0.id] == nil } ?? false
			if isAtBottom, isLive, !hasSwitched, isNewMessage, collectionView.window != nil, let flight = context.flight,
				flight.itemID == newItems.last?.id {
				context.flight = nil
				fly(flight, snapshot)
				// Extra layout passes would delay the animation of the composer.
				guard !changed.isEmpty else {
					return hasSwitched
				}
			} else if isAtBottom, isLive, !hasSwitched {
				dataSource.apply(snapshot, animatingDifferences: isNewMessage && collectionView.window != nil)
			} else {
				applyKeepingPosition(snapshot)
			}
			Task { redrawVisibleCells() }
			return hasSwitched
		}

		/// Inserts a new message that moves from the composer to its place in the timeline.
		private func fly(_ flight: MessageFlight, _ snapshot: NSDiffableDataSourceSnapshot<Int, ItemID>) {
			layout.slidesNewMessages = false
			UIView.animate(springDuration: Animation.keyboardDuration, bounce: 0, options: .allowUserInteraction) {
				dataSource.apply(snapshot, animatingDifferences: true)
			}
			layout.slidesNewMessages = true
			guard let cell = dataSource.indexPath(for: .event(flight.itemID)).flatMap(collectionView.cellForItem) else {
				return
			}
			// The height of the composer has just changed, but the timeline hasn't started moving yet.
			let oldOffset = collectionView.layer.presentation()?.bounds.minY ?? collectionView.contentOffset.y
			let distance = collectionView.contentOffset.y - oldOffset
			flight.start(row: cell.contentView, scrollDistance: distance)
		}

		/// Pages without any visible messages don't cause new cells to be displayed, so the delegate isn't enough.
		private func loadVisibleEdges() {
			for indexPath in collectionView.indexPathsForVisibleItems {
				loadMore(near: indexPath)
			}
		}

		private func loadMore(near indexPath: IndexPath) {
			if !isPaused, indexPath.item >= items.count - 10 {
				onReachStart()
			}
			if !isLive, indexPath.item < 10 {
				onReachEnd()
			}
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
				item(at: indexPath) != nil && (collectionView.layoutAttributesForItem(at: indexPath)?.frame.minY ?? 0) >= top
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
				collectionView.contentOffset.y = max(
					collectionView.contentOffset.y + position - oldPosition, -collectionView.contentInset.top
				)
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

		/// Has to be called before updating the items, as they're replaced when jumping to an event that isn't loaded.
		func prepareJump(_ request: Int) {
			guard request != handledScrollRequest else {
				return
			}
			jump?.cancel()
			jump = nil
			// Rooms that are opened at a specific message are still being pushed.
			guard collectionView.window != nil, creationTime.duration(to: .now) > .seconds(0.5),
				!UIAccessibility.isReduceMotionEnabled
			else {
				return
			}
			jump = TimelineJump(from: visiblePositions, in: collectionView)
		}

		func handleScrollRequest(_ request: Int, target: String?, hasSwitched: Bool) {
			guard request != handledScrollRequest else {
				return
			}
			handledScrollRequest = request
			guard let target else {
				collectionView.setContentOffset(CGPoint(x: 0, y: -collectionView.contentInset.top), animated: false)
				collectionView.layoutIfNeeded()
				redrawVisibleCells()
				animateJump(isOlder: false)
				return
			}
			guard let item = items.values.first(where: { $0.receiptEventIDs.contains(target) }),
				let indexPath = dataSource.indexPath(for: .event(item.id)), hasSwitched || !isFullyVisible(indexPath)
			else {
				return
			}
			let isOlder = isOlder(item, at: indexPath)
			// Cell heights are only estimates until they've been displayed, so one jump may not be enough.
			for _ in 0..<2 {
				collectionView.scrollToItem(at: indexPath, at: .centeredVertically, animated: false)
				collectionView.layoutIfNeeded()
			}
			remeasureVisibleCells()
			collectionView.scrollToItem(at: indexPath, at: .centeredVertically, animated: false)
			collectionView.layoutIfNeeded()
			animateJump(isOlder: isOlder)
		}

		private func animateJump(isOlder: Bool) {
			guard let jump else {
				return
			}
			let moved = visiblePositions.lazy.compactMap { id, position in
				jump.oldPositions[id].map { $0 - position }
			}.first
			let height = collectionView.bounds.height
			jump.animate(distance: moved ?? (isOlder ? height : -height))
		}

		private var visiblePositions: [EventRowID: Double] {
			var positions: [EventRowID: Double] = [:]
			for indexPath in collectionView.indexPathsForVisibleItems {
				if case .event(let id)? = dataSource.itemIdentifier(for: indexPath) {
					positions[id] = visiblePosition(of: .event(id))
				}
			}
			return positions
		}

		private func isFullyVisible(_ indexPath: IndexPath) -> Bool {
			guard let frame = collectionView.layoutAttributesForItem(at: indexPath)?.frame else {
				return false
			}
			let visible = collectionView.bounds.inset(by: collectionView.contentInset)
			return frame.minY >= visible.minY && frame.maxY <= visible.maxY
		}

		/// Whether a message is older than the ones that were visible before jumping to it.
		private func isOlder(_ item: TimelineItem, at indexPath: IndexPath) -> Bool {
			guard let previous = jump?.oldPositions.keys.max() else {
				return true
			}
			if let previousPath = dataSource.indexPath(for: .event(previous)) {
				return indexPath > previousPath
			}
			return context.room.event(rowID: previous).map { item.event.timestamp < $0.timestamp } ?? true
		}

		// MARK: Delegate

		func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
			context.resizingItem = nil
			stopClosingMenu()
		}

		func scrollViewDidScroll(_ scrollView: UIScrollView) {
			hover?.refresh()
			if context.isAtBottom != isAtBottom {
				let isAtBottom = isAtBottom
				Task { context.isAtBottom = isAtBottom }
			}
		}

		func collectionView(
			_ collectionView: UICollectionView, willDisplay cell: UICollectionViewCell, forItemAt indexPath: IndexPath
		) {
			Task { loadMore(near: indexPath) }
		}

		private var displayedItems: [TimelineItem] {
			dataSource.snapshot().itemIdentifiers.reversed().compactMap { id in
				guard case .event(let rowID) = id else {
					return nil
				}
				return items[rowID]
			}
		}

		private func item(at indexPath: IndexPath) -> TimelineItem? {
			guard case .event(let rowID)? = dataSource.itemIdentifier(for: indexPath) else {
				return nil
			}
			return items[rowID]
		}

		// MARK: Swipe to reply

		func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
			guard let recognizer = recognizer as? UIPanGestureRecognizer else {
				return true
			}
			let velocity = recognizer.velocity(in: collectionView)
			let location = recognizer.location(in: collectionView)
			guard velocity.x < 0, abs(velocity.x) > abs(velocity.y) * 1.5, !isInHorizontalScrollView(location),
				let indexPath = collectionView.indexPathForItem(at: location), let item = item(at: indexPath),
				let cell = collectionView.cellForItem(at: indexPath) as? StableCell,
				EventMenu(item, context, session).canReply
			else {
				return false
			}
			activeSwipe = (item, cell.swipe)
			return true
		}

		private func isInHorizontalScrollView(_ location: CGPoint) -> Bool {
			var view = collectionView.hitTest(location, with: nil)
			while let current = view, current !== collectionView {
				if let scrollView = current as? UIScrollView, scrollView.contentSize.width > scrollView.bounds.width {
					return true
				}
				view = current.superview
			}
			return false
		}

		@objc
		private func handleSwipe(_ recognizer: UIPanGestureRecognizer) {
			guard let activeSwipe else {
				return
			}
			switch recognizer.state {
			case .began, .changed:
				activeSwipe.state.update(translation: recognizer.translation(in: collectionView).x)
			default:
				if recognizer.state == .ended, activeSwipe.state.isTriggered {
					context.reply(to: activeSwipe.item.event)
				}
				activeSwipe.state.reset(animated: true)
				self.activeSwipe = nil
			}
		}

		// MARK: Context menu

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
			// The message is still hidden if the closing animation of its previous menu hasn't finished,
			// which means the old snapshot has to be reused.
			menuSnapshots = menuSnapshots.filter { $0.key == liftedEvent }
			return targetedPreview(indexPath)
		}

		func collectionView(
			_ collectionView: UICollectionView, contextMenuConfiguration configuration: UIContextMenuConfiguration,
			dismissalPreviewForItemAt indexPath: IndexPath
		) -> UITargetedPreview? {
			// The preview moves to a fixed position, which would be wrong if the timeline moves along with the keyboard.
			if hasMovedDuringMenu {
				UIView.performWithoutAnimation { setLifted(nil) }
				return emptyPreview(indexPath)
			}
			return targetedPreview(indexPath)
		}

		func collectionView(
			_ collectionView: UICollectionView, willDisplayContextMenu configuration: UIContextMenuConfiguration,
			animator: (any UIContextMenuInteractionAnimating)?
		) {
			guard let indexPath = configuration.identifier as? IndexPath, let item = item(at: indexPath) else {
				return
			}
			// Menus don't have a preview on Mac.
			guard !Platform.isMac else {
				return
			}
			setLifted(item.id)
			let menu = EventMenu(item, context, session)
			guard menu.canReact, let window = collectionView.window, let snapshot = menuSnapshots[item.id],
				let barEdge = snapshot.barEdge
			else {
				return
			}
			let model = menu.reactionBar { [weak collectionView] in
				collectionView?.contextMenuInteraction?.dismissMenu()
			}
			let bar = ReactionBarOverlay(model, session: session, roomID: context.room.roomID, in: window)
			reactionBar?.hide()
			reactionBar = bar
			Task { await bar.show(at: barEdge, ofPreview: snapshot.previewBounds.size, from: container) }
		}

		func collectionView(
			_ collectionView: UICollectionView, willEndContextMenuInteraction configuration: UIContextMenuConfiguration,
			animator: (any UIContextMenuInteractionAnimating)?
		) {
			reactionBar?.hide()
			reactionBar = nil
			guard let animator else {
				setLifted(nil)
				return
			}
			isClosingMenu = true
			// Another menu can be opened before the animation finishes, even for the same message.
			let lift = liftCount
			animator.addCompletion { [weak self] in
				if self?.liftCount == lift {
					self?.setLifted(nil)
				}
			}
		}

		/// The closing animation doesn't follow the timeline, so it has to be cut short when the timeline moves.
		private func stopClosingMenu() {
			guard isClosingMenu else {
				return
			}
			for preview in menuPreviews.allObjects {
				preview.isHidden = true
			}
			setLifted(nil)
		}

		private func setLifted(_ id: EventRowID?) {
			for (event, rect) in [(liftedEvent, nil), (id, id.flatMap { menuSnapshots[$0]?.rect })] {
				if let event, let indexPath = dataSource.indexPath(for: .event(event)) {
					(collectionView.cellForItem(at: indexPath) as? StableCell)?.liftedRect = rect
				}
			}
			liftedEvent = id
			liftCount += 1
			hasMovedDuringMenu = false
			isClosingMenu = false
		}

		/// Makes the current preview disappear, unlike returning nil, which would display the cell upside down.
		private func emptyPreview(_ indexPath: IndexPath) -> UITargetedPreview? {
			guard let cell = collectionView.cellForItem(at: indexPath), container.window != nil else {
				return nil
			}
			let frame = container.convert(cell.bounds, from: cell)
			let parameters = UIPreviewParameters()
			parameters.backgroundColor = .clear
			parameters.visiblePath = UIBezierPath()
			parameters.shadowPath = UIBezierPath()
			let view = UIView(frame: CGRect(origin: .zero, size: frame.size))
			let target = UIPreviewTarget(container: container, center: CGPoint(x: frame.midX, y: frame.midY))
			return UITargetedPreview(view: view, parameters: parameters, target: target)
		}

		/// Creates a preview outside of the flipped view, as it would be displayed upside down otherwise.
		private func targetedPreview(_ indexPath: IndexPath) -> UITargetedPreview? {
			guard let cell = collectionView.cellForItem(at: indexPath), let item = item(at: indexPath),
				container.window != nil
			else {
				return nil
			}
			// The timeline may already be moving when the menu closes, so a new snapshot could have the wrong content.
			let snapshot = menuSnapshots[item.id] ?? menuSnapshot(of: cell, item)
			menuSnapshots[item.id] = snapshot
			let frame = container.convert(snapshot.rect, from: cell)
			let content = UIImageView(image: snapshot.image)
			content.backgroundColor = background.resolvedColor(with: container.traitCollection)
			menuPreviews.add(content)
			// Only subviews of the preview can be hidden while it's being animated.
			let bounds = snapshot.previewBounds
			let view = UIView(frame: CGRect(origin: .zero, size: bounds.size))
			content.frame.origin.y = -bounds.minY
			content.layer.cornerRadius = 16
			content.layer.cornerCurve = .continuous
			content.clipsToBounds = true
			view.addSubview(content)
			let parameters = UIPreviewParameters()
			parameters.backgroundColor = .clear
			parameters.visiblePath = UIBezierPath(rect: view.bounds)
			parameters.shadowPath = UIBezierPath(roundedRect: content.frame, cornerRadius: 16)
			let center = CGPoint(x: frame.midX, y: frame.minY + bounds.midY)
			let target = UIPreviewTarget(container: container, center: center)
			return UITargetedPreview(view: view, parameters: parameters, target: target)
		}

		private func menuSnapshot(of cell: UICollectionViewCell, _ item: TimelineItem) -> MenuSnapshot {
			let frame = container.convert(cell.bounds, from: cell)
				.inset(by: UIEdgeInsets(top: -1, left: 4, bottom: -1, right: 4))
			// Parts of long messages that are outside the screen haven't been drawn.
			let visible = frame.intersection(container.bounds)
			let rect = visible.isEmpty ? frame : visible
			let image = UIGraphicsImageRenderer(bounds: rect).image { _ in
				container.drawHierarchy(in: container.bounds, afterScreenUpdates: false)
			}
			let canReact = !Platform.isMac && EventMenu(item, context, session).canReact
			return MenuSnapshot(
				image: image, rect: cell.convert(rect, from: container),
				barEdge: canReact ? reactionBarEdge(forMessageAt: rect) : nil
			)
		}

		/// The system places the menu above previews whose center is in the lower half of the window, and lets it cover
		/// that end of the preview if there isn't enough space. The bar has to be at the other end to stay visible.
		private func reactionBarEdge(forMessageAt rect: CGRect) -> ReactionBar.Edge {
			guard let window = container.window else {
				return .top
			}
			return window.convert(rect, from: container).midY > window.bounds.midY ? .bottom : .top
		}
	}

	/// Sheets move along with drags that start at the top of a scroll view, which is the wrong direction in a flipped view.
	///
	/// There's no API for disabling that, so drags are made to start slightly away from the edge instead.
	private final class FlippedCollectionView: UICollectionView {
		/// Called once after the next layout pass.
		var onLayout: (() -> Void)?

		override func layoutSubviews() {
			super.layoutSubviews()
			onLayout?()
			onLayout = nil
		}

		override func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
			let shouldBegin = super.gestureRecognizerShouldBegin(recognizer)
			if shouldBegin, recognizer === panGestureRecognizer {
				contentOffset.y = max(contentOffset.y, 1 - adjustedContentInset.top)
			}
			return shouldBegin
		}
	}

	/// Makes new messages slide in with the existing ones instead of fading in on top of them.
	private final class TimelineLayout: UICollectionViewCompositionalLayout {
		private var newMessages: Set<Int> = []
		/// Whether new messages come from below the timeline rather than being placed directly in their final position.
		var slidesNewMessages = true
		/// How much the timeline needs to scroll on the next layout pass to keep the top of a resized item in place.
		var heightChange = 0.0

		init() {
			var configuration = UICollectionLayoutListConfiguration(appearance: .plain)
			configuration.showsSeparators = false
			configuration.backgroundColor = .clear
			super.init { _, environment in
				NSCollectionLayoutSection.list(using: configuration, layoutEnvironment: environment)
			}
		}

		@available(*, unavailable)
		required init?(coder: NSCoder) {
			fatalError("init(coder:) has not been implemented")
		}

		override func invalidateLayout(with context: UICollectionViewLayoutInvalidationContext) {
			if let collectionView, heightChange != 0 {
				let offset = collectionView.contentOffset.y
				context.contentOffsetAdjustment.y = max(heightChange, -collectionView.contentInset.top - offset)
				heightChange = 0
				UIView.performWithoutAnimation { super.invalidateLayout(with: context) }
			} else {
				super.invalidateLayout(with: context)
			}
		}

		override func prepare(forCollectionViewUpdates updates: [UICollectionViewUpdateItem]) {
			super.prepare(forCollectionViewUpdates: updates)
			let inserted = Set(updates.lazy.filter { $0.updateAction == .insert }.compactMap(\.indexPathAfterUpdate?.item))
			newMessages = Set((0..<inserted.count).prefix(while: inserted.contains))
		}

		override func finalizeCollectionViewUpdates() {
			super.finalizeCollectionViewUpdates()
			newMessages = []
		}

		override func initialLayoutAttributesForAppearingItem(at indexPath: IndexPath) -> UICollectionViewLayoutAttributes? {
			guard newMessages.contains(indexPath.item),
				let attributes = layoutAttributesForItem(at: indexPath)?.copy() as? UICollectionViewLayoutAttributes,
				let last = layoutAttributesForItem(at: IndexPath(item: newMessages.count - 1, section: indexPath.section))
			else {
				return super.initialLayoutAttributesForAppearingItem(at: indexPath)
			}
			if slidesNewMessages {
				attributes.transform = CGAffineTransform(translationX: 0, y: -last.frame.maxY)
			}
			return attributes
		}
	}

	/// SwiftUI content can be measured slightly differently on each layout pass due to pixel rounding,
	/// which would make the collection view get stuck in a layout loop.
	private final class StableCell: UICollectionViewCell {
		let swipe = ReplySwipe()
		/// Called with the change in height when the content has a different size than the cell.
		var onResize: (Double) -> Void = { _ in }

		/// Whether changes to the frame can be animated. The content would also be animated if they are.
		var isAnimated = true

		override func apply(_ attributes: UICollectionViewLayoutAttributes) {
			if isAnimated {
				super.apply(attributes)
			} else {
				UIView.performWithoutAnimation {
					super.apply(attributes)
					layoutIfNeeded()
				}
			}
		}

		/// The part of the cell that's hidden because it's displayed in the preview of a context menu.
		var liftedRect: CGRect? {
			didSet {
				guard liftedRect != oldValue else {
					return
				}
				contentView.layer.mask = liftedRect.map { rect in
					// The cell can be resized while the menu is open, so the mask extends far outside it.
					let path = CGMutablePath()
					path.addRect(rect.insetBy(dx: -10_000, dy: -10_000))
					path.addRect(rect.insetBy(dx: -100, dy: 0))
					let mask = CAShapeLayer()
					mask.path = path
					mask.fillRule = .evenOdd
					return mask
				}
			}
		}

		/// Rows would otherwise grow and shrink while scrolling past the edges of the screen.
		override var safeAreaInsets: UIEdgeInsets { .zero }

		override func prepareForReuse() {
			super.prepareForReuse()
			swipe.reset(animated: false)
		}

		override func preferredLayoutAttributesFitting(
			_ attributes: UICollectionViewLayoutAttributes
		) -> UICollectionViewLayoutAttributes {
			let preferred = super.preferredLayoutAttributesFitting(attributes)
			if abs(preferred.size.height - attributes.size.height) < 1 {
				preferred.size.height = attributes.size.height
			} else {
				onResize(preferred.size.height - attributes.size.height)
			}
			return preferred
		}
	}
}
