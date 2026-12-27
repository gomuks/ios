extension RoomStore {
	private static let gomuksAvatar = "mxc://maunium.net/nDpAldyJKmHQApuIJhVmprFq"

	/// Returns a command that sends another event with the same content.
	///
	/// The profile of the sender can be included as a per-message profile, unless the content already has one.
	public func rawCommand(for event: Event, includingProfile: Bool = false) -> String {
		var content = event.content
		if event.sender == BotCommand.gomuksSource {
			content = [
				"msgtype": "m.text", "body": "", "format": "org.matrix.custom.html",
				"formatted_body": .string(event.localContent?.sanitizedHTML ?? ""),
			]
		}
		if includingProfile, content[PerMessageProfile.key] == nil {
			let avatar = event.sender == BotCommand.gomuksSource ? Self.gomuksAvatar : member(event.sender)?.avatarURL
			content = content.setting(PerMessageProfile.key, [
				"id": .string(event.sender),
				"displayname": .string(displayName(event.sender)),
				"avatar_url": .string(avatar ?? ""),
			])
		}
		let type = CommandText.quote(event.type)
		// Words are separated by single spaces when parsing, so the first one has to be in the indentation.
		let json = String(decoding: content.serialized(pretty: true), as: UTF8.self)
		if let stateKey = event.stateKey {
			return "/rawstate \(type) \(CommandText.quote(stateKey)) \(json)"
		}
		return "/\(!event.isEncrypted && meta.isEncrypted ? "unencryptedraw" : "raw") \(type) \(json)"
	}
}
