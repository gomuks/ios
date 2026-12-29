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
						.modifier(Themed())
						.environment(session)
						.environment(session.client)
						// Views that are being closed after switching backends must keep the environment they had.
						.id(ObjectIdentifier(session))
				} else {
					LoginView()
				}
			}
			.modifier(CallInterface())
			.background(WindowTint(colors: sessions.current?.preferences.colors(.themeAccent) ?? ThemeColors()))
			.environment(sessions)
			.environment(delegate.calls)
			.onOpenURL { sessions.current?.open($0) }
		}
		.onChange(of: scenePhase, initial: true) { _, phase in
			sessions.scenePhaseChanged(to: phase)
			// iPads resize the app in the background to take screenshots in both orientations. The app is often suspended
			// before the animations caused by that finish, so the columns would slide into place after reopening it.
			if phase == .background {
				UIView.setAnimationsEnabled(false)
			} else if phase == .active {
				UIView.setAnimationsEnabled(true)
			}
		}
	}
}
