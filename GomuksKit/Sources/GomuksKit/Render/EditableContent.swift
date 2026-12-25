extension Event {
	private var isGallery: Bool { ["m.gallery", "dm.filament.gallery"].contains(messageType) }

	/// The text that can be edited, which doesn't include the filename of media without a caption.
	public var editableText: String {
		if type != EventType.sticker, editableMedia != nil, !isGallery, !MediaContent.hasCaption(content) {
			return ""
		}
		return localContent?.editSource ?? content["body"]?.string ?? ""
	}

	/// The media in the message as base content for an edit, or nil if the message doesn't have any.
	/// Everything related to the caption is left out, as the backend adds it back based on the new text.
	public var editableMedia: JSONValue? {
		let base = content.setting("m.relates_to", nil).setting("m.mentions", nil)
		if type == EventType.sticker {
			return base.setting("msgtype", "m.sticker")
		}
		let withoutCaption = base.setting("format", nil).setting("formatted_body", nil)
		if isGallery {
			return withoutCaption.setting("body", "")
		}
		guard let media = MediaContent(content), media.uri != nil else {
			return nil
		}
		return withoutCaption.merging(["filename": .string(media.filename), "body": .string(media.filename)])
	}
}
