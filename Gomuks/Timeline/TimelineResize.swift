import SwiftUI

/// Animates the rest of the timeline when the height of a message changes and its top stays in place.
///
/// Animating the actual layout would move the top of the message, as SwiftUI and UIKit animations aren't exactly in sync.
/// The timeline changes instantly instead, and everything that isn't in its old place on the screen is moved there first.
@MainActor
struct TimelineResize {
	private let collectionView: UICollectionView
	private let indexPath: IndexPath
	private let change: Double
	private let oldOffset: Double
	/// Newer messages, which may be outside the screen after the change.
	private let snapshots: [IndexPath: UIView]

	/// Has to be created before the layout changes.
	init(of indexPath: IndexPath, by change: Double, in collectionView: UICollectionView) {
		self.collectionView = collectionView
		self.indexPath = indexPath
		self.change = change
		oldOffset = collectionView.contentOffset.y
		var snapshots: [IndexPath: UIView] = [:]
		if change > 0 {
			for cell in collectionView.visibleCells {
				if let path = collectionView.indexPath(for: cell), path < indexPath,
					let snapshot = cell.snapshotView(afterScreenUpdates: false) {
					UIView.performWithoutAnimation { snapshot.frame = cell.frame }
					snapshots[path] = snapshot
				}
			}
		}
		self.snapshots = snapshots
	}

	/// Has to be called right after the layout has changed.
	func animate() {
		// The top of the message moves if there aren't enough newer messages to fill the screen.
		let shift = change - (collectionView.contentOffset.y - oldOffset)
		if abs(shift) >= 1 {
			animate(collectionView.layer, "bounds.origin.y", from: shift)
		}
		var visible: Set<IndexPath> = []
		for cell in collectionView.visibleCells {
			// Self-sizing is always animated by the collection view.
			cell.layer.removeAnimation(forKey: "position")
			cell.layer.removeAnimation(forKey: "bounds.size")
			if let path = collectionView.indexPath(for: cell), path < indexPath {
				visible.insert(path)
				animate(cell.layer, "position.y", from: change)
			}
		}
		for (path, snapshot) in snapshots where !visible.contains(path) {
			UIView.performWithoutAnimation { collectionView.addSubview(snapshot) }
			CATransaction.begin()
			CATransaction.setCompletionBlock { snapshot.removeFromSuperview() }
			animate(snapshot.layer, "position.y", from: change)
			CATransaction.commit()
		}
	}

	func removeSnapshots() {
		for snapshot in snapshots.values {
			snapshot.removeFromSuperview()
		}
	}

	private func animate(_ layer: CALayer, _ keyPath: String, from distance: Double) {
		let animation = CASpringAnimation(perceptualDuration: Animation.detailsDuration, bounce: 0)
		animation.keyPath = keyPath
		animation.isAdditive = true
		animation.fromValue = distance
		animation.toValue = 0
		animation.duration = animation.settlingDuration
		// SwiftUI animations start slightly later. The time of the layer can be behind the global one, which would keep
		// everything in its old place on top of the resized message until the layer catches up.
		animation.beginTime = layer.convertTime(CACurrentMediaTime(), from: nil) + 0.025
		animation.fillMode = .backwards
		layer.add(animation, forKey: nil)
	}
}
