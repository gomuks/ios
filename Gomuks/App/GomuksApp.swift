import GomuksKit
import SwiftUI

@main
struct GomuksApp: App {
	@State private var account = Account()
	@Environment(\.scenePhase) private var scenePhase

	var body: some Scene {
		WindowGroup {
			Group {
				if let session = account.session {
					MainView(session: session)
						.id(ObjectIdentifier(session))
						.environment(session)
						.environment(session.client)
				} else {
					LoginView()
				}
			}
			.environment(account)
			.onOpenURL { account.session?.open($0) }
		}
		.onChange(of: scenePhase, initial: true) { _, phase in
			account.session?.scenePhaseChanged(to: phase)
		}
	}
}
