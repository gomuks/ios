import Foundation

public enum Platform {
	/// Whether the iPad app is running on a Mac, which means that there's a pointer and a hardware keyboard.
	///
	/// Debug builds can use `GOMUKS_SIMULATE_MAC` to test the desktop interactions in a simulator.
	public static let isMac: Bool = {
		#if DEBUG
		if ProcessInfo.processInfo.environment["GOMUKS_SIMULATE_MAC"] != nil {
			return true
		}
		#endif
		return ProcessInfo.processInfo.isiOSAppOnMac
	}()
}
