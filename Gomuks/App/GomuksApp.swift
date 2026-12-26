import GomuksKit
import SwiftUI

@main
struct GomuksApp: App {
	@UIApplicationDelegateAdaptor private var delegate: AppDelegate
	@Environment(\.scenePhase) private var scenePhase

	private var sessions: SessionManager { delegate.sessions }

	var body: some Scene {
		WindowGroup {
			Group {
				if let session = sessions.current {
					MainView(session: session)
						.environment(session)
						.environment(session.client)
						// Views that are being closed after switching backends must keep the environment they had.
						.id(ObjectIdentifier(session))
				} else {
					LoginView()
				}
			}
			.environment(sessions)
			.onOpenURL { sessions.current?.open($0) }
		}
		.onChange(of: scenePhase, initial: true) { _, phase in
			sessions.scenePhaseChanged(to: phase)
		}
	}
}
