import GomuksKit
import PhotosUI
import QuickLookThumbnailing
import SwiftUI

struct ComposerView: View {
	@Bindable var context: RoomContext

	@Environment(Session.self) private var session
	@Environment(\.theme) private var theme
	@State private var isFocused = false
	@State private var pickedPhoto: PhotosPickerItem?
	@State private var isPickingPhoto = false
	@State private var isPickingFile = false
	@State private var isUsingCamera = false
	@State private var capturedFile: URL?
	/// A file that will be uploaded after choosing the options.
	@State private var pendingAttachment: Attachment?
	@State private var isPickingEmoji = false
	@State private var isPickingSticker = false
	@State private var isPickingGIF = false
	@State private var isPickingLocation = false
	@State private var recorder = VoiceRecorder()
	@State private var lastTypingSent = Date.distantPast

	private var client: Client { session.client }
	private var room: RoomStore { context.room }

	private var isUploading: Bool {
		if case .uploading? = context.attachment?.state { true } else { false }
	}

	private var canSend: Bool {
		if let attachment = context.attachment {
			return attachment.content != nil
		}
		return !context.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
	}

	private var offersPreviews: Bool {
		client.preferences.bool(.sendBundledURLPreviews, roomID: room.roomID)
	}

	private var sendsOnReturn: Bool { !client.preferences.bool(.ctrlEnterSend, roomID: room.roomID) }

	var body: some View {
		VStack(spacing: 8) {
			if room.meta.isTombstoned, !context.ignoresPermissions {
				TombstoneBar(context: context)
			} else if context.canSendMessages {
				ComposerSuggestions(context: context, highlightsFirst: sendsOnReturn)
				composer
			} else {
				VStack(spacing: 0) {
					Text("You don't have permission to send messages")
						.font(.footnote)
						.foregroundStyle(.secondary)
						.multilineTextAlignment(.center)
					ShowComposerButton(context: context)
				}
				.padding(.horizontal, 20)
				.padding(.top, 10)
				.glassEffect(in: .rect(cornerRadius: 24))
			}
		}
		.padding(.horizontal, 12)
		.padding(.bottom, 8)
		.photosPicker(isPresented: $isPickingPhoto, selection: $pickedPhoto, matching: .any(of: [.images, .videos]))
		.fileImporter(isPresented: $isPickingFile, allowedContentTypes: [.item], onCompletion: importFile)
		.fullScreenCover(isPresented: $isUsingCamera, onDismiss: attachCapture) {
			CameraView { capturedFile = $0 }.ignoresSafeArea()
		}
		.sheet(item: $pendingAttachment) { attachment in
			UploadOptionsView(attachment: attachment) { upload(attachment) }
		}
		.sheet(isPresented: $isPickingEmoji) {
			EmojiPicker(room: room) { insert($0) }
		}
		.sheet(isPresented: $isPickingSticker) {
			StickerPicker(room: room) { sticker in
				submit { try await client.sendMessage(
					"", in: room, baseContent: sticker.messageContent, replyTo: $0, threadRoot: context.threadRoot,
					lastThreadEvent: context.lastThreadEvent
				) }
			}
		}
		.sheet(isPresented: $isPickingGIF) {
			GIFPicker(room: room) { gif in
				guard context.editing == nil else {
					attach(Attachment(content: gif.messageContent))
					return
				}
				submit { try await client.sendMessage(
					"", in: room, baseContent: gif.messageContent, replyTo: $0, threadRoot: context.threadRoot,
					lastThreadEvent: context.lastThreadEvent
				) }
			}
		}
		.sheet(isPresented: $isPickingLocation) {
			LocationPicker(
				description: context.editing == nil ? "" : context.draft, isEditing: context.editing != nil
			) { location, description in
				if let editing = context.editing {
					change(editing, to: location, description: description)
					return
				}
				submit { try await client.sendLocation(
					location, description: description, in: room, replyTo: $0, threadRoot: context.threadRoot,
					lastThreadEvent: context.lastThreadEvent
				) }
			}
		}
		.sheet(item: $context.commandForm) { form in
			CommandForm(invocation: form.invocation, room: room, title: "/\(form.invocation.command.name)") { invocation in
				run(invocation)
			}
		}
		.onChange(of: pickedPhoto) { _, item in importPhoto(item) }
		.onChange(of: context.wantsFocus, initial: true) { _, wantsFocus in
			if wantsFocus {
				isFocused = true
				context.wantsFocus = false
			}
		}
		.onChange(of: context.droppedFile, initial: true) { _, file in
			if let file {
				context.droppedFile = nil
				attach(file)
			}
		}
		.onAppear {
			if Platform.isMac {
				context.wantsFocus = true
			}
		}
		.onChange(of: context.draft, initial: true) { _, draft in context.previews.update(text: draft) }
		.onChange(of: context.draft) { _, draft in updateTyping(isEmpty: draft.isEmpty) }
		.onDisappear {
			stopTyping()
			recorder.cancel()
		}
	}

	private var composer: some View {
		GlassEffectContainer(spacing: 8) {
			HStack(alignment: .bottom, spacing: 8) {
				if !recorder.isRecording {
					attachmentMenu
				}
				VStack(alignment: .leading, spacing: 0) {
					ComposerContextBar(context: context)
					if offersPreviews {
						PreviewDraftBar(context: context)
					}
					if recorder.isRecording {
						VoiceRecordingBar(recorder: recorder, finish: finishRecording)
					} else {
						inputRow
					}
				}
				.clipShape(.rect(cornerRadius: 22))
				// Interactive glass would block taps on the part of the attachment menu that's on top of it.
				.glassEffect(in: .rect(cornerRadius: 22))
			}
		}
	}

	private var inputRow: some View {
		HStack(alignment: .bottom, spacing: 4) {
			ComposerTextView(
				text: $context.draft, isFocused: $isFocused,
				placeholder: context.attachment == nil ? room.meta.isEncrypted ? "Encrypted message" : "Message" : "Caption",
				anchors: context.composerAnchors, sendsOnReturn: sendsOnReturn, actions: .init(
					submit: send, paste: paste, drop: { context.drop([$0], session: session) },
					canDrop: { context.canAttach }, acceptSuggestion: { context.acceptSuggestion },
					cancel: { cancelAction }, editLast: context.editLastMessage
				)
			)
			Button("Emoji", systemImage: "face.smiling") { isPickingEmoji = true }
				.buttonStyle(.icon(width: 34, height: 44))
				.foregroundStyle(.secondary)
			if canSend || isUploading || context.editing != nil {
				Button(action: send) {
					Image(systemName: context.editing == nil ? "arrow.up" : "checkmark")
						.font(.body.bold())
						.foregroundStyle(canSend ? theme.onAccent : .white)
						.frame(width: 34, height: 34)
						.background(canSend ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary), in: .circle)
				}
				.buttonStyle(.plain)
				.disabled(!canSend)
				.accessibilityLabel(context.editing == nil ? "Send" : "Save edit")
				.accessibilityIdentifier("send")
				.padding(5)
				.transition(.scale.combined(with: .opacity))
			}
		}
		.padding(.trailing, canSend || isUploading || context.editing != nil ? 0 : 8)
		.animation(.snappy, value: canSend)
	}

	private var attachmentMenu: some View {
		Menu {
			Button("Photo or Video", systemImage: "photo") { isPickingPhoto = true }
			if CameraView.isAvailable {
				Button("Camera", systemImage: "camera") { isUsingCamera = true }
			}
			Button("File", systemImage: "folder") { isPickingFile = true }
			Button("Voice Message", systemImage: "mic", action: startRecording)
			if context.editing == nil {
				Button("Sticker", systemImage: "face.dashed") { isPickingSticker = true }
			}
			Button("GIF", systemImage: "sparkles.rectangle.stack") { isPickingGIF = true }
			Button("Location", systemImage: "mappin.and.ellipse") { isPickingLocation = true }
		} label: {
			Image(systemName: "plus")
				.font(.title3)
				.frame(width: 44, height: 44)
				.contentShape(.circle)
		}
		.menuOrder(.fixed)
		.buttonStyle(.plain)
		.glassEffect(.regular.interactive(), in: .circle)
		.disabled(context.attachment != nil)
		.accessibilityLabel("Attach")
	}

	// MARK: Attachments

	private func startRecording() {
		session.perform {
			try await recorder.start()
			isFocused = false
		}
	}

	private func finishRecording() {
		if let file = recorder.finish() {
			attach(file, isVoice: true)
		}
	}

	private func attachCapture() {
		if let file = capturedFile {
			capturedFile = nil
			attach(file)
		}
	}

	/// The options are always available for commands, as they may need something else than the defaults.
	private var showsUploadOptions: Bool {
		client.preferences.bool(.uploadDialog, roomID: room.roomID)
			|| context.command.map { !$0.command.isPrefix } ?? false
	}

	private func attach(_ file: URL) {
		attach(file, isVoice: false)
	}

	private func attach(_ file: URL, isVoice: Bool) {
		let attachment = Attachment(file: file, isVoice: isVoice)
		guard !context.isEditingSticker else {
			attachment.discard()
			return
		}
		attachment.options?.encrypt = room.meta.isEncrypted
		if !isVoice, showsUploadOptions {
			pendingAttachment = attachment
		} else {
			upload(attachment)
		}
	}

	private func upload(_ attachment: Attachment) {
		attachment.upload(with: client.connection)
		attach(attachment)
	}

	private func attach(_ attachment: Attachment) {
		context.attachment?.discard()
		withAnimation(.keyboard) { context.attachment = attachment }
		if Platform.isMac {
			context.wantsFocus = true
		}
	}

	private func paste(_ item: NSItemProvider) {
		guard !context.isEditingSticker, let type = item.pastedType else {
			return
		}
		session.perform {
			// Files from the clipboard have random names.
			let name = type.conforms(to: .image) ? "image" : type.conforms(to: .movie) ? "video" : "file"
			attach(try await item.attachment(type, fallbackName: name))
		}
	}

	private func importPhoto(_ item: PhotosPickerItem?) {
		guard let item else {
			return
		}
		pickedPhoto = nil
		session.perform {
			if let media = try await item.loadTransferable(type: PickedMedia.self) {
				attach(media.file)
			}
		}
	}

	private func importFile(_ result: Result<URL, any Error>) {
		session.perform {
			let url = try result.get()
			let isScoped = url.startAccessingSecurityScopedResource()
			defer {
				if isScoped {
					url.stopAccessingSecurityScopedResource()
				}
			}
			attach(try Attachment.temporaryCopy(of: url))
		}
	}

	private func insert(_ emoji: Emoji) {
		if emoji.customURI != nil {
			context.draft += MatrixMarkdown.customEmoji(emoji.name, url: emoji.key)
		} else {
			context.draft += emoji.key
		}
	}

	/// What the escape key does, or nil if it should be handled by something else.
	private var cancelAction: (() -> Void)? {
		if context.editing != nil {
			{ withAnimation(.keyboard) { context.stopEditing() } }
		} else if context.replyTo != nil {
			{ withAnimation(.keyboard) { context.replyTo = nil } }
		} else {
			nil
		}
	}

	// MARK: Sending

	private func send() {
		guard canSend else {
			return
		}
		let text = context.draft
		if context.editing == nil, let invocation = context.command {
			if invocation.isIncomplete {
				context.commandForm = .init(invocation: invocation)
			} else {
				run(invocation)
			}
			return
		}
		let replyTo = context.replyTo
		let mentionsRoom = context.mentionsRoom
		let editing = context.editing
		let baseContent = context.attachment?.content
		let previews = offersPreviews || editing != nil ? context.previews.previews : []
		let isShowingNewest = context.isShowingNewest
		var placeholder: Event?
		let isSpoiler = baseContent.flatMap { MediaContent($0) }?.isSpoiler ?? false
		let thumbnail = isSpoiler ? nil : context.attachment?.imageRequest.flatMap(session.media.cachedImage)?.image
			?? context.attachment?.thumbnail

		withAnimation(.keyboard) {
			if editing == nil {
				if isShowingNewest {
					placeholder = client.addPlaceholder(
						text, in: room, baseContent: baseContent, replyTo: replyTo, threadRoot: context.threadRoot,
						lastThreadEvent: context.lastThreadEvent
					)
					context.flight = placeholder.flatMap {
						MessageFlight(itemID: $0.rowID, from: context.composerAnchors, image: thumbnail)
					}
				}
				context.draft = ""
				context.replyTo = nil
				context.attachment?.discard()
				context.attachment = nil
				context.previews.reset()
			} else {
				context.stopEditing()
			}
		}
		stopTyping()
		session.perform { [placeholder] in
			do {
				try await client.sendMessage(
					text, in: room, baseContent: baseContent, replyTo: replyTo, editing: editing,
					threadRoot: context.threadRoot, lastThreadEvent: context.lastThreadEvent,
					urlPreviews: previews, mentionsRoom: mentionsRoom, placeholder: placeholder
				)
				if editing == nil {
					ShareSuggestions.donate(room.meta, session: session)
				}
				if !isShowingNewest, editing == nil {
					context.scrollToBottom()
				}
			} catch {
				if context.draft.isEmpty {
					context.draft = text
					context.mentionsRoom = mentionsRoom
					context.replyTo = replyTo
				}
				throw error
			}
		}
	}

	private func change(_ event: Event, to location: GeoLocation, description: String) {
		session.perform {
			try await client.sendLocation(location, description: description, in: room, editing: event)
			if context.editing?.eventID == event.eventID {
				withAnimation(.keyboard) { context.stopEditing() }
			}
		}
	}

	/// Sends something other than the draft, which is left in the composer.
	private func submit(_ action: @escaping @MainActor (_ replyTo: ReplyTarget?) async throws -> Void) {
		let replyTo = context.replyTo
		let isShowingNewest = context.isShowingNewest
		withAnimation(.keyboard) { context.replyTo = nil }
		session.perform {
			do {
				try await action(replyTo)
				ShareSuggestions.donate(room.meta, session: session)
				if !isShowingNewest {
					context.scrollToBottom()
				}
			} catch {
				context.replyTo = context.replyTo ?? replyTo
				throw error
			}
		}
	}

	private func run(_ invocation: CommandInvocation) {
		let content = context.attachment?.content
		let text = context.draft
		withAnimation(.keyboard) {
			context.draft = ""
			context.attachment?.discard()
			context.attachment = nil
			context.previews.reset()
		}
		stopTyping()
		submit { replyTo in
			do {
				guard try await !session.runLocally(invocation, in: context) else {
					return
				}
				try await client.sendCommand(
					invocation, in: room, attachment: content, replyTo: replyTo, threadRoot: context.threadRoot,
					lastThreadEvent: context.lastThreadEvent
				)
			} catch {
				if context.draft.isEmpty {
					context.draft = text
				}
				throw error
			}
		}
	}

	private func updateTyping(isEmpty: Bool) {
		if isEmpty {
			stopTyping()
		} else if isFocused, context.editing == nil, lastTypingSent.timeIntervalSinceNow < -5 {
			lastTypingSent = .now
			Task { try? await client.setTyping(true, in: room) }
		}
	}

	private func stopTyping() {
		guard lastTypingSent != .distantPast else {
			return
		}
		lastTypingSent = .distantPast
		Task { try? await client.setTyping(false, in: room) }
	}
}

/// Shows what the message being written is related to, like a reply, an edit or an attachment, and who it mentions.
private struct ComposerContextBar: View {
	@Bindable var context: RoomContext
	@Environment(Session.self) private var session

	var body: some View {
		VStack(spacing: 0) {
			if let editing = context.editing {
				bar("Editing message", editing, icon: "pencil") {
					context.stopEditing()
				}
			} else if let replyTo = context.replyTo {
				bar(
					"Replying to \(context.room.displayName(replyTo.event.sender))", replyTo.event,
					icon: "arrowshape.turn.up.left",
					canSilence: replyTo.canMention(inThread: context.threadRoot)
				) {
					context.replyTo = nil
				}
			}
			if let attachment = context.attachment {
				AttachmentBar(
					attachment: attachment, canRemove: !context.isEditingSticker, anchors: context.composerAnchors
				) {
					attachment.discard()
					withAnimation(.keyboard) { context.attachment = nil }
				} retry: {
					attachment.upload(with: session.client.connection)
				}
				.transition(.composerBar)
			}
			if context.canMentionRoom {
				Toggle(isOn: $context.mentionsRoom) {
					Label("Mention @room", systemImage: context.mentionsRoom ? "bell" : "bell.slash")
						.font(.caption.weight(.semibold))
				}
				.controlSize(.mini)
				.padding(.leading, 16)
				.padding(.trailing, 14)
				.padding(.top, 10)
				.transition(.composerBar)
			}
		}
	}

	private var silenceButton: some View {
		let isSilent = context.replyTo?.isSilent ?? false
		return Button(
			isSilent ? "Mention sender" : "Don't mention sender", systemImage: isSilent ? "bell.slash" : "bell"
		) {
			context.replyTo?.isSilent.toggle()
		}
		.buttonStyle(.icon(width: 36, height: 36))
		.foregroundStyle(isSilent ? AnyShapeStyle(.secondary) : AnyShapeStyle(.tint))
	}

	private func bar(
		_ title: String, _ event: Event, icon: String, canSilence: Bool = false, cancel: @escaping () -> Void
	) -> some View {
		HStack(spacing: 10) {
			Button {
				session.jump(to: event.eventID, from: context)
			} label: {
				HStack(spacing: 10) {
					Image(systemName: icon).foregroundStyle(.tint)
					VStack(alignment: .leading, spacing: 1) {
						Text(title).font(.caption.weight(.semibold))
						Text(EventSummary.text(event, in: context.room)).font(.caption).foregroundStyle(.secondary)
					}
					.lineLimit(1)
				}
				.padding(.leading, 16)
				.frame(maxWidth: .infinity, minHeight: 36, alignment: .leading)
				.contentShape(.rect)
			}
			.buttonStyle(.plain)
			.accessibilityHint("Jumps to the message")
			HStack(spacing: 0) {
				if canSilence {
					silenceButton
				}
				CancelButton { withAnimation(.keyboard, cancel) }
			}
		}
		.padding(.trailing, 6)
		.padding(.top, 8)
		.transition(.composerBar)
	}
}

extension AnyTransition {
	/// Keeps the bar in place above the text field while the edge of the composer moves over it.
	static var composerBar: AnyTransition {
		.move(edge: .top).combined(with: .asymmetric(
			insertion: .opacity.animation(.easeInOut(duration: 0.15)),
			removal: .opacity.animation(.easeOut(duration: 0.1))
		))
	}
}

struct CancelButton: View {
	let action: () -> Void

	var body: some View {
		Button("Cancel", systemImage: "xmark.circle.fill", action: action)
			.buttonStyle(.icon(width: 36, height: 36))
			.foregroundStyle(.secondary)
	}
}

private struct AttachmentBar: View {
	let attachment: Attachment
	let canRemove: Bool
	let anchors: ComposerAnchors
	let cancel: () -> Void
	let retry: () -> Void
	@Environment(\.displayScale) private var displayScale
	@Environment(Session.self) private var session

	var body: some View {
		HStack(spacing: 10) {
			Group {
				if let thumbnail = attachment.thumbnail {
					Image(uiImage: thumbnail).resizable().scaledToFill()
				} else {
					Image(systemName: attachment.isVoice ? "waveform" : "doc.fill").foregroundStyle(.tint)
				}
			}
			.frame(width: 44, height: 44)
			.background(.fill.tertiary)
			.clipShape(.rect(cornerRadius: 8))
			.onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { anchors.thumbnailFrame = $0 }
			VStack(alignment: .leading, spacing: 3) {
				Text(attachment.isVoice ? "Voice message" : attachment.name).font(.caption.weight(.semibold)).lineLimit(1).truncationMode(.middle)
				switch attachment.state {
				case .uploading(let progress):
					ProgressView(value: progress)
				case .ready:
					Text(attachment.file == nil ? "Attached" : "Ready to send").font(.caption).foregroundStyle(.secondary)
				case .failed(let error):
					Button("\(error) Tap to retry.", action: retry)
						.buttonStyle(.plain)
						.font(.caption)
						.foregroundStyle(.red)
						.lineLimit(2)
				}
			}
			.frame(maxWidth: .infinity, alignment: .leading)
			HStack(spacing: 0) {
				if attachment.canBeSpoiler {
					spoilerButton
				}
				if canRemove {
					Button("Remove attachment", systemImage: "xmark.circle.fill", action: cancel)
						.buttonStyle(.icon(width: 36, height: 36))
						.foregroundStyle(.secondary)
				}
			}
		}
		.padding(.leading, 12)
		.padding(.trailing, 6)
		.padding(.top, 10)
		.task(id: ObjectIdentifier(attachment)) {
			if attachment.thumbnail == nil {
				attachment.thumbnail = await loadThumbnail()
			}
		}
		.task(id: attachment.imageRequest) {
			// Avoids having to download the image again when it's displayed in the timeline.
			if let file = attachment.file, let options = attachment.options, options.kind == .image,
				!options.changesAppearance, let request = attachment.imageRequest {
				_ = try? await session.media.cache(file, as: request)
			}
		}
	}

	private var spoilerButton: some View {
		Button(
			attachment.isSpoiler ? "Don't mark as spoiler" : "Mark as spoiler",
			systemImage: attachment.isSpoiler ? "eye.slash" : "eye"
		) {
			attachment.isSpoiler.toggle()
		}
		.buttonStyle(.icon(width: 36, height: 36))
		.foregroundStyle(attachment.isSpoiler ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
	}

	private func loadThumbnail() async -> UIImage? {
		if let file = attachment.file {
			let request = QLThumbnailGenerator.Request(
				fileAt: file, size: CGSize(width: 44, height: 44), scale: displayScale, representationTypes: .thumbnail
			)
			return try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: request).uiImage
		}
		guard case .ready(let content) = attachment.state else {
			return nil
		}
		let item = (content["items"] ?? content["itemtypes"])?.array?.first ?? content
		guard let media = MediaContent(item, isSticker: content["msgtype"] == "m.sticker") else {
			return nil
		}
		let isImage = media.kind == .image
		guard let uri = isImage ? media.uri : media.thumbnailURI else {
			return nil
		}
		let isEncrypted = isImage ? media.isEncrypted : media.isThumbnailEncrypted
		return try? await session.media.image(
			ImageRequest(uri: uri, isEncrypted: isEncrypted, maxPixelSize: 256)
		).image
	}
}

extension Attachment {
	/// The request that's used for displaying the image after it has been sent.
	fileprivate var imageRequest: ImageRequest? {
		guard case .ready(let content) = state, let media = MediaContent(content, isSticker: false), media.kind == .image else {
			return nil
		}
		return media.uri.map { ImageRequest(uri: $0, isEncrypted: media.isEncrypted) }
	}
}

private struct ShowComposerButton: View {
	let context: RoomContext

	var body: some View {
		Button("Show composer anyway") {
			withAnimation(.keyboard) { context.ignoresPermissions = true }
			context.wantsFocus = true
		}
		.font(.footnote)
		.buttonStyle(.plain)
		.foregroundStyle(.tint)
		.padding(.vertical, 10)
		.contentShape(.rect)
	}
}

private struct TombstoneBar: View {
	let context: RoomContext
	@Environment(Session.self) private var session
	@Environment(\.theme) private var theme

	private var room: RoomStore { context.room }

	private var fallbackText: String {
		room.meta.replacementRoomID == nil ? "This room has been shut down" : "This room has been replaced"
	}

	var body: some View {
		HStack {
			VStack(alignment: .leading, spacing: 0) {
				Text(room.meta.tombstoneBody ?? fallbackText).font(.footnote).padding(.top, 4)
				ShowComposerButton(context: context)
			}
			Spacer()
			if let replacement = room.meta.replacementRoomID {
				Button("Go to new room") {
					let via = room.stateEvent(EventType.tombstone).map { [MatrixID.serverName($0.sender)] } ?? []
					session.open(replacement, via: via, from: room.roomID)
				}
				.foregroundStyle(theme.onAccent)
				.buttonStyle(.glassProminent)
			}
		}
		.padding(.leading, 16)
		.padding(8)
		.glassEffect(in: .rect(cornerRadius: 24))
	}
}
