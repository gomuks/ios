import GomuksKit
import SwiftUI

struct LoginView: View {
	/// Whether the login screen is shown for adding another backend.
	var isAdding = false
	@Environment(SessionManager.self) private var sessions
	@Environment(\.dismiss) private var dismiss
	@State private var server = ""
	@State private var username = ""
	@State private var password = ""
	@State private var connectionMode = BackendProfile.ConnectionMode.eager
	@State private var allowsNotifications = true
	@State private var errorMessage: String?
	@State private var isLoggingIn = false
	@FocusState private var focus: Field?

	private enum Field {
		case server, username, password
	}

	private var isComplete: Bool { !server.isEmpty && !username.isEmpty && !password.isEmpty }

	var body: some View {
		NavigationStack {
			Form {
				Section {
					TextField("Server address", text: $server)
						.textContentType(.URL)
						.keyboardType(.URL)
						.focused($focus, equals: .server)
						.submitLabel(.next)
						.onSubmit { focus = .username }
					TextField("Username", text: $username)
						.textContentType(.username)
						.focused($focus, equals: .username)
						.submitLabel(.next)
						.onSubmit { focus = .password }
					SecureField("Password", text: $password)
						.textContentType(.password)
						.focused($focus, equals: .password)
						.submitLabel(.go)
						.onSubmit(logIn)
				} header: {
					VStack(spacing: 12) {
						Image(.logo)
							.resizable()
							.scaledToFit()
							.frame(width: 96, height: 96)
						Text("gomuks")
							.font(.largeTitle.bold())
							.foregroundStyle(.primary)
					}
					.frame(maxWidth: .infinity)
					.padding(.vertical, 24)
					.accessibilityElement(children: .combine)
				} footer: {
					Text("Use the address and login details of your gomuks backend, not your Matrix account.")
				}
				if let errorMessage {
					Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
						.foregroundStyle(.red)
				}
				if isAdding {
					Section {
						StayConnectedToggle(mode: $connectionMode)
					} footer: {
						StayConnectedToggle.explanation
					}
					Section {
						NotificationsToggle(isOn: $allowsNotifications)
					} footer: {
						NotificationsToggle.explanation
					}
				}
			}
			.textInputAutocapitalization(.never)
			.autocorrectionDisabled()
			.toolbar {
				if isAdding {
					ToolbarItem(placement: .cancellationAction) {
						Button(role: .close) { dismiss() }
					}
				}
			}
			.interactiveDismissDisabled(isLoggingIn)
			.safeAreaInset(edge: .bottom) {
				Button(action: logIn) {
					Group {
						if isLoggingIn {
							ProgressView()
						} else {
							Text("Log in")
						}
					}
					.frame(maxWidth: .infinity)
				}
				.buttonStyle(.glassProminent)
				.controlSize(.extraLarge)
				.disabled(!isComplete || isLoggingIn)
				.padding()
				.frame(maxWidth: 500)
			}
		}
	}

	private func logIn() {
		guard isComplete, !isLoggingIn else {
			return
		}
		guard let url = Credentials.parseServer(server) else {
			errorMessage = "Invalid server address"
			return
		}
		isLoggingIn = true
		errorMessage = nil
		Task {
			defer { isLoggingIn = false }
			do {
				try await sessions.add(
					server: url, username: username, password: password, connectionMode: connectionMode,
					allowsNotifications: allowsNotifications
				)
			} catch {
				errorMessage = error.localizedDescription
			}
		}
	}
}
