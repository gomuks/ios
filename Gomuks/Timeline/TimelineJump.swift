import GomuksKit
import SwiftUI

/// Animates jumping to another part of the timeline.
///
/// The position of the target is only known after everything around it has been laid out, so the timeline moves there
/// instantly, and then slides into place together with a snapshot of the old content. Messages in between are skipped.
@MainActor
final class TimelineJump {
	private static let animationKey = "jump"

	/// Where the messages that were visible before jumping were, relative to the bottom of the screen.
	let oldPositions: [EventRowID: Double]
	private let collectionView: UICollectionView
	private let snapshot: UIView
	private let clip = UIView()

	/// Has to be created before the timeline changes.
	init?(from oldPositions: [EventRowID: Double], in collectionView: UICollectionView) {
		guard let snapshot = collectionView.superview?.snapshotView(afterScreenUpdates: false) else {
			return nil
		}
		self.oldPositions = oldPositions
		self.collectionView = collectionView
		self.snapshot = snapshot
	}

	/// Has to be called right after jumping. The distance is positive if the content moves down.
	func animate(distance: Double) {
		guard let container = collectionView.superview else {
			return
		}
		let bounds = container.bounds
		let distance = min(max(distance, -bounds.height), bounds.height)
		guard abs(distance) >= 1 else {
			return
		}
		// Messages that are still visible aren't included in the snapshot, as they would be drawn twice.
		let leaving = CGRect(
			x: 0, y: distance > 0 ? bounds.height - distance : 0, width: bounds.width, height: abs(distance)
		)
		UIView.performWithoutAnimation {
			clip.isUserInteractionEnabled = false
			clip.clipsToBounds = true
			clip.frame = leaving.offsetBy(dx: 0, dy: distance)
			snapshot.frame = CGRect(origin: CGPoint(x: 0, y: -leaving.minY), size: bounds.size)
			clip.addSubview(snapshot)
			container.insertSubview(clip, aboveSubview: collectionView)
		}
		let animation = CASpringAnimation(perceptualDuration: Animation.jumpDuration, bounce: 0)
		animation.keyPath = "position.y"
		animation.isAdditive = true
		animation.fromValue = -distance
		animation.toValue = 0
		animation.duration = animation.settlingDuration
		CATransaction.begin()
		CATransaction.setCompletionBlock { [clip] in clip.removeFromSuperview() }
		for view in [collectionView, clip] {
			view.layer.add(animation, forKey: Self.animationKey)
		}
		CATransaction.commit()
	}

	func cancel() {
		collectionView.layer.removeAnimation(forKey: Self.animationKey)
		clip.removeFromSuperview()
	}
}
