import GomuksKit
import PhotosUI
import SwiftUI

/// Edits the name, avatar and other basic details of a room. The state of the room must be loaded before opening this.
struct RoomEditor: View {
	let room: RoomStore

	@Environment(Session.self) private var session
	@Environment(\.dismiss) private var dismiss
	@State private var original: RoomDetails
	@State private var details: RoomDetails
	@State private var newAvatar: Attachment?
	@State private var pickedPhoto: PhotosPickerItem?
	@State private var isPickingPhoto = false
	@State private var isConfirmingDiscard = false
	@State private var isSaving = false
	@State private var errorMessage: String?

	private var client: Client { session.client }

	/// The details including the new avatar if it has been uploaded.
	private var edited: RoomDetails {
		var edited = details
		if case .ready(let content)? = newAvatar?.state {
			edited.setAvatar(uploaded: content)
		}
		return edited
	}

	private var hasChanges: Bool { newAvatar != nil || details != original }

	private var canSave: Bool {
		switch newAvatar?.state {
		case .uploading, .failed: false
		case .ready, nil: edited != original
		}
	}

	init(room: RoomStore) {
		self.room = room
		let details = RoomDetails(room)
		_original = State(initialValue: details)
		_details = State(initialValue: details)
	}

	var body: some View {
		NavigationStack {
			form
				.disabled(isSaving)
				.navigationTitle(room.meta.type == "m.space" ? "Edit space" : "Edit room")
				.navigationBarTitleDisplayMode(.inline)
				.toolbar { toolbar }
		}
		.interactiveDismissDisabled(isSaving || hasChanges)
		.photosPicker(isPresented: $isPickingPhoto, selection: $pickedPhoto, matching: .images)
		.onChange(of: pickedPhoto) { _, item in importPhoto(item) }
		.onDisappear { newAvatar?.discard() }
		// The alert of the session can't be presented on top of this sheet.
		.alert(
			"Something went wrong", isPresented: Binding { errorMessage != nil } set: { if !$0 { errorMessage = nil } }
		) {
		} message: {
			Text(errorMessage ?? "")
		}
	}

	private var form: some View {
		Form {
			avatarSection
			Section("Name") {
				TextField(room.meta.displayName, text: $details.name)
					.accessibilityLabel("Name")
					.disabled(!canEdit(EventType.roomName))
			}
			Section("Topic") {
				TextField("No topic", text: $details.topic, axis: .vertical)
					.lineLimit(3...10)
					.accessibilityLabel("Topic")
					.disabled(!canEdit(EventType.roomTopic))
			}
			Section {
				picker(
					"Who can join", selection: $details.joinRule, original: original.joinRule,
					options: room.supportedJoinRules, name: Self.joinRuleName
				)
				.disabled(!canEdit(EventType.joinRules))
			} footer: {
				if ["restricted", "knock_restricted"].contains(details.joinRule), !room.allowedJoinRooms.isEmpty {
					Text("Allowed spaces: \(room.allowedJoinRooms.map(roomName).joined(separator: ", "))")
				}
			}
			Section {
				picker(
					"Who can read history", selection: $details.historyVisibility, original: original.historyVisibility,
					options: ["world_readable", "shared", "invited", "joined"], name: Self.historyVisibilityName
				)
				.disabled(!canEdit(EventType.historyVisibility))
			} footer: {
				Text("Changes only apply to new messages.")
			}
		}
	}

	@ToolbarContentBuilder
	private var toolbar: some ToolbarContent {
		ToolbarItem(placement: .cancellationAction) {
			Button(role: .cancel) {
				if hasChanges {
					isConfirmingDiscard = true
				} else {
					dismiss()
				}
			}
			.disabled(isSaving)
			.confirmationDialog("Discard changes?", isPresented: $isConfirmingDiscard) {
				Button("Discard changes", role: .destructive) { dismiss() }
			}
		}
		ToolbarItem(placement: .confirmationAction) {
			if isSaving {
				ProgressView()
			} else {
				Button(role: .confirm, action: save).disabled(!canSave)
			}
		}
	}

	// MARK: Avatar

	private var avatarSection: some View {
		Section {
			VStack(spacing: 12) {
				if canEdit(EventType.roomAvatar) {
					Menu {
						Button("Choose photo", systemImage: "photo") { isPickingPhoto = true }
						if edited.avatarURL != nil {
							Button("Remove avatar", systemImage: "trash", role: .destructive) {
								discardNewAvatar()
								details.removeAvatar()
							}
						}
					} label: {
						VStack(spacing: 12) {
							avatar
							Text("Edit avatar")
								.foregroundStyle(.tint)
								.padding(.horizontal, 12)
								.padding(.vertical, 6)
								.background(.fill.tertiary, in: .capsule)
						}
					}
					.buttonStyle(.plain)
					.accessibilityLabel("Edit avatar")
				} else {
					avatar
				}
				if let newAvatar, case .failed(let error) = newAvatar.state {
					Button("\(error) Tap to retry.") { upload(newAvatar) }
						.buttonStyle(.borderless)
						.font(.caption)
						.foregroundStyle(.red)
				}
			}
			.frame(maxWidth: .infinity)
		}
		.listRowBackground(Color.clear)
	}

	@ViewBuilder
	private var avatar: some View {
		let size = 96.0
		if let newAvatar {
			ZStack {
				if let thumbnail = newAvatar.thumbnail {
					Image(uiImage: thumbnail).resizable().scaledToFill()
				}
				if case .uploading(let progress) = newAvatar.state {
					Color.black.opacity(0.4)
					ProgressView(value: progress).tint(.white).padding(.horizontal, 16)
				}
			}
			.frame(width: size, height: size)
			.background(.fill.tertiary)
			.clipShape(.circle)
		} else {
			// Rooms without their own avatar may have a generated one.
			let url = original.avatarURL == nil ? room.meta.avatar : details.avatarURL
			AvatarView(
				id: room.meta.dmUserID ?? room.roomID, name: details.name.isEmpty ? room.meta.name : details.name,
				url: url, size: size
			)
		}
	}

	private func importPhoto(_ item: PhotosPickerItem?) {
		guard let item else {
			return
		}
		pickedPhoto = nil
		perform {
			guard let media = try await item.loadTransferable(type: PickedMedia.self) else {
				return
			}
			let attachment = Attachment(file: media.file)
			discardNewAvatar()
			newAvatar = attachment
			upload(attachment)
			let data = try Data(contentsOf: media.file, options: .mappedIfSafe)
			attachment.thumbnail = try await MediaLoader.decode(data, maxPixelSize: 512).image
		}
	}

	private func upload(_ attachment: Attachment) {
		// Avatars are public, and re-encoding removes metadata like the location where the photo was taken.
		if attachment.options?.mimeType == UploadOptions.Encoding.jpeg.rawValue {
			attachment.options?.encoding = .jpeg
		}
		attachment.upload(with: client.connection)
	}

	private func discardNewAvatar() {
		newAvatar?.discard()
		newAvatar = nil
	}

	// MARK: Saving

	private func save() {
		let changes = edited.changes(from: original, in: room)
		isSaving = true
		perform {
			defer { isSaving = false }
			for change in changes {
				try await client.setState(change.type, change.content, in: room)
			}
			dismiss()
		}
	}

	private func perform(_ action: @escaping @MainActor () async throws -> Void) {
		Task {
			do {
				try await action()
			} catch is CancellationError {
			} catch {
				errorMessage = error.localizedDescription
			}
		}
	}

	// MARK: Options

	private func canEdit(_ type: String) -> Bool {
		room.canSendState(type, as: client.userID)
	}

	private func roomName(_ roomID: String) -> String {
		session.store.room(roomID)?.meta.displayName ?? roomID
	}

	private func picker(
		_ title: String, selection: Binding<String>, original: String, options: [String],
		name: @escaping (String) -> String
	) -> some View {
		Picker(title, selection: selection) {
			ForEach(options.contains(original) ? options : options + [original], id: \.self) { Text(name($0)) }
		}
	}

	static func joinRuleName(_ rule: String) -> String {
		switch rule {
		case "public": "Anyone"
		case "knock_restricted": "Space members or by request"
		case "restricted": "Space members"
		case "knock": "By request"
		case "invite": "Invite only"
		default: rule
		}
	}

	static func historyVisibilityName(_ visibility: String) -> String {
		switch visibility {
		case "world_readable": "Anyone"
		case "shared": "All members"
		case "invited": "Members since invited"
		case "joined": "Members since joined"
		default: visibility
		}
	}
}
