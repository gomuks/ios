import GomuksKit
import Intents
import SwiftUI

@objc(ShareViewController)
final class ShareViewController: UIViewController {
	override func viewDidLoad() {
		super.viewDidLoad()
		let content = SharedContent(extensionContext)
		let room = (extensionContext?.intent as? INSendMessageIntent)?.conversationIdentifier
			.map(RoomReference.init(conversationID:))
		let host = UIHostingController(rootView: ShareView(content: content, suggestedRoom: room) { [weak self] isSent in
			content.discard()
			if isSent {
				self?.extensionContext?.completeRequest(returningItems: nil)
			} else {
				self?.extensionContext?.cancelRequest(withError: CocoaError(.userCancelled))
			}
		})
		addChild(host)
		host.view.frame = view.bounds
		host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
		view.addSubview(host.view)
		host.didMove(toParent: self)
	}
}
