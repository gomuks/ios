import Foundation
import Observation

public enum PreferenceLevel: String, CaseIterable, Sendable, Identifiable {
	case account, device, roomAccount, roomDevice

	public var id: String { rawValue }
	public var isRoom: Bool { self == .roomAccount || self == .roomDevice }
	public var isLocal: Bool { self == .device || self == .roomDevice }
}

public enum PreferenceKind: Sendable, Hashable {
	case toggle
	case choice([String])
	/// A list of the general room filters that are hidden.
	case hiddenFilters
	/// An object that can be parsed as `ThemeColors`.
	case themeColors
}

/// Preferences shared with gomuks web, using the same keys and defaults. Web doesn't support `messageBubbles`,
/// `hiddenPseudoSpaces` and the theme.
/// Preferences that only make sense in a browser are intentionally not listed.
public enum Preference: String, CaseIterable, Sendable, Identifiable {
	case sendReadReceipts = "send_read_receipts"
	case sendTypingNotifications = "send_typing_notifications"
	case sendBundledURLPreviews = "send_bundled_url_previews"
	case displayReadReceipts = "display_read_receipts"
	case showMediaPreviews = "show_media_previews"
	case autoplayGIFs = "autoplay_gifs"
	case gifProvider = "gif_provider"
	case showInlineImages = "show_inline_images"
	case showInviteAvatars = "show_invite_avatars"
	case codeBlockLineWrap = "code_block_line_wrap"
	case codeBlockTheme = "code_block_theme"
	case showHiddenEvents = "show_hidden_events"
	case showRedactedEvents = "show_redacted_events"
	case showMembershipEvents = "show_membership_events"
	case showProfileChanges = "show_profile_changes"
	case renderURLPreviews = "render_url_previews"
	case messageBubbles = "message_bubbles"
	case themeAccent = "ios_theme_accent"
	case themeBackground = "ios_theme_background"
	case smallReplies = "small_replies"
	case smallThreads = "small_threads"
	case showDateSeparators = "show_date_separators"
	case showRoomEmojiPacks = "show_room_emoji_packs"
	case uploadDialog = "upload_dialog"
	case ctrlEnterSend = "ctrl_enter_send"
	case hideFingerprint = "hide_fingerprint"
	case roomListPreview = "room_list_preview"
	case roomListStyle = "room_list_style"
	case hiddenPseudoSpaces = "hidden_pseudo_spaces"
	case pinFavorites = "pin_favorites"
	case pinLowPriority = "pin_low_priority"
	case muteLowPriority = "mute_low_priority"
	case alphabeticalOrder = "alphabetical_order"
	case lowBandwidth = "low_bandwidth"

	public var id: String { rawValue }

	public var levels: [PreferenceLevel] {
		switch self {
		case .showInviteAvatars, .roomListStyle, .hiddenPseudoSpaces, .pinFavorites, .pinLowPriority, .muteLowPriority,
			.alphabeticalOrder:
			[.account, .device]
		case .lowBandwidth:
			[.device]
		default:
			PreferenceLevel.allCases
		}
	}

	public var kind: PreferenceKind {
		switch self {
		case .codeBlockTheme: .choice(Self.codeBlockThemes)
		case .gifProvider: .choice(GIFProvider.allCases.map(\.rawValue))
		case .roomListStyle: .choice(["compact", "default", "spacious"])
		case .hiddenPseudoSpaces: .hiddenFilters
		case .themeAccent, .themeBackground: .themeColors
		default: .toggle
		}
	}

	public var defaultValue: JSONValue { defaultValue(onMac: Platform.isMac) }

	func defaultValue(onMac isMac: Bool) -> JSONValue {
		switch self {
		// Same as the check for mobile devices in web.
		case .ctrlEnterSend: .bool(!isMac)
		case .showMediaPreviews, .autoplayGIFs, .showInviteAvatars, .codeBlockLineWrap, .messageBubbles, .smallReplies,
			.hideFingerprint, .pinFavorites, .pinLowPriority, .muteLowPriority, .alphabeticalOrder:
			false
		case .codeBlockTheme: "auto"
		case .gifProvider: "klipy"
		case .roomListStyle: "default"
		case .hiddenPseudoSpaces: []
		case .themeAccent, .themeBackground: [:]
		default: true
		}
	}

	public func isValid(_ value: JSONValue) -> Bool {
		switch kind {
		case .toggle: value.bool != nil
		case .choice(let options): value.string.map(options.contains) ?? false
		case .hiddenFilters: value.array?.allSatisfy { $0.string != nil } ?? false
		case .themeColors: value.object != nil
		}
	}

	public var title: String {
		switch self {
		case .sendReadReceipts: "Send read receipts"
		case .sendTypingNotifications: "Send typing notifications"
		case .sendBundledURLPreviews: "Send bundled URL previews"
		case .displayReadReceipts: "Display read receipts"
		case .showMediaPreviews: "Show image and video previews"
		case .autoplayGIFs: "Autoplay video GIFs"
		case .gifProvider: "GIF provider"
		case .showInlineImages: "Show inline images"
		case .showInviteAvatars: "Show avatars in invites"
		case .codeBlockLineWrap: "Code block line wrap"
		case .codeBlockTheme: "Code block theme"
		case .showHiddenEvents: "Show hidden events"
		case .showRedactedEvents: "Show redacted event placeholders"
		case .showMembershipEvents: "Show membership events"
		case .showProfileChanges: "Show profile change events"
		case .renderURLPreviews: "Render URL previews"
		case .messageBubbles: "Message bubbles"
		case .themeAccent: "Accent color"
		case .themeBackground: "Timeline background"
		case .smallReplies: "Compact reply style"
		case .smallThreads: "Compact thread messages"
		case .showDateSeparators: "Show date separators"
		case .showRoomEmojiPacks: "Show room emoji packs"
		case .uploadDialog: "Show upload options"
		case .ctrlEnterSend: "Use Ctrl+Enter to send"
		case .hideFingerprint: "Hide fingerprint"
		case .roomListPreview: "Previews in room list"
		case .roomListStyle: "Room list style"
		case .hiddenPseudoSpaces: "Built-in spaces"
		case .pinFavorites: "Pin favorites to top"
		case .pinLowPriority: "Pin low priority to bottom"
		case .muteLowPriority: "No unreads in low priority"
		case .alphabeticalOrder: "Alphabetical room list"
		case .lowBandwidth: "Low bandwidth mode"
		}
	}

	public var explanation: String {
		switch self {
		case .sendReadReceipts: "If disabled, read receipts are only synced to your own devices."
		case .sendTypingNotifications: "Should typing notifications be sent to other users?"
		case .sendBundledURLPreviews: "Should the composer offer fetching URL previews to bundle in outgoing messages?"
		case .displayReadReceipts: "Should read receipts be shown in the timeline?"
		case .showMediaPreviews: "If disabled, images and videos are only downloaded and shown after tapping them."
		case .autoplayGIFs: "Whether GIF-like videos should play in a loop automatically instead of after tapping."
		case .gifProvider: "The service to use for searching GIFs."
		case .showInlineImages: "If disabled, custom emojis and other inline images are replaced with their text."
		case .showInviteAvatars: "If disabled, the avatar of the room or inviter is not shown for invites."
		case .codeBlockLineWrap: "Whether to wrap long lines in code blocks instead of scrolling horizontally."
		case .codeBlockTheme: "The syntax highlighting theme to use for code blocks."
		case .showHiddenEvents: "Whether hidden events should be visible in the timeline."
		case .showRedactedEvents: "Whether redacted events should leave a placeholder behind in the timeline."
		case .showMembershipEvents: "Whether membership events should be visible in the timeline."
		case .showProfileChanges: "Whether profile changes should be visible in the timeline."
		case .renderURLPreviews: "Whether to show URL previews in the timeline."
		case .messageBubbles: "Whether to show messages in bubbles, with your own messages on the opposite side."
		case .themeAccent: "The color of buttons, links, unread counters and your own message bubbles."
		case .themeBackground: "The color behind messages."
		case .smallReplies: "Whether to show replies as a single line above the message."
		case .smallThreads: "Whether thread messages should only take a single line in the main timeline."
		case .showDateSeparators: "Whether messages on different days should have a date separator between them."
		case .showRoomEmojiPacks: "If disabled, only your personal emoji packs are shown in all rooms."
		case .uploadDialog: "Whether files can be renamed, resized, converted, etc before uploading them."
		case .ctrlEnterSend: """
			Disable sending on enter and use Ctrl+Enter or ⌘Enter for sending instead. \
			If disabled, Shift+Enter adds a new line.
			"""
		case .hideFingerprint: "Avoid sending data that's easily fingerprintable."
		case .roomListPreview: "Should the room list have previews of message contents?"
		case .roomListStyle: "Change how much space room list entries take."
		case .hiddenPseudoSpaces: "Choose which built-in room lists are shown above your own spaces."
		case .pinFavorites: "Always keep favorited rooms at the top of the room list."
		case .pinLowPriority: "Always keep low priority rooms at the bottom of the room list."
		case .muteLowPriority: "Hide the unread message counter in low priority rooms. Notifications are still counted."
		case .alphabeticalOrder: "Sort rooms by name instead of recent activity."
		case .lowBandwidth: """
			Cache the room list on this device and only fetch changes when connecting. \
			If disabled, all rooms are fetched again every time the app is opened.
			"""
		}
	}

	private static let codeBlockThemes = [
		"auto", "abap", "algol_nu", "algol", "arduino", "autumn", "average", "base16-snazzy", "borland", "bw",
		"catppuccin-frappe", "catppuccin-latte", "catppuccin-macchiato", "catppuccin-mocha", "colorful", "doom-one2",
		"doom-one", "dracula", "emacs", "friendly", "fruity", "github-dark", "github", "gruvbox-light", "gruvbox",
		"hrdark", "hr_high_contrast", "igor", "lovelace", "manni", "modus-operandi", "modus-vivendi", "monokailight",
		"monokai", "murphy", "native", "nord", "onedark", "onesenterprise", "paraiso-dark", "paraiso-light", "pastie",
		"perldoc", "pygments", "rainbow_dash", "rose-pine-dawn", "rose-pine-moon", "rose-pine", "rrt",
		"solarized-dark256", "solarized-dark", "solarized-light", "swapoff", "tango", "tokyonight-day",
		"tokyonight-moon", "tokyonight-night", "tokyonight-storm", "trac", "vim", "vs", "vulcan", "witchhazel",
		"xcode-dark", "xcode",
	]
}

/// Holds the raw preference values from all levels and resolves the effective ones.
@MainActor @Observable
public final class PreferenceStore {
	private var account: JSONValue = .object([:])
	private var device: JSONValue
	private var roomAccount: [String: JSONValue] = [:]
	private var roomDevice: [String: JSONValue] = [:]
	/// Bumped on every change to any level.
	public private(set) var revision = 0
	@ObservationIgnored private let defaults: UserDefaults
	@ObservationIgnored private var loadedRooms: Set<String> = []

	private static let globalKey = "global_prefs"
	private static let roomKeyPrefix = "prefs-"
	private static func roomKey(_ roomID: String) -> String { roomKeyPrefix + roomID }
	private static let accountKey = "account_prefs"
	private static let roomAccountKey = "room_account_prefs"

	public init(defaults: UserDefaults = .standard) {
		self.defaults = defaults
		device = Self.load(Self.globalKey, from: defaults)
		// Notification actions need account preferences before connecting to the backend.
		account = Self.load(Self.accountKey, from: defaults)
		roomAccount = Self.load(Self.roomAccountKey, from: defaults).object ?? [:]
	}

	private static func load(_ key: String, from defaults: UserDefaults) -> JSONValue {
		defaults.data(forKey: key).flatMap { try? JSONValue(parsing: $0) } ?? .object([:])
	}

	/// Reads the device-specific preferences of a room. Must be called before reading preferences for the room.
	func loadRoom(_ roomID: String) {
		guard loadedRooms.insert(roomID).inserted else {
			return
		}
		let stored = Self.load(Self.roomKey(roomID), from: defaults)
		if !stored.isEmptyObject {
			roomDevice[roomID] = stored
		}
	}

	func setAccount(_ content: JSONValue, roomID: String? = nil) {
		if let roomID {
			roomAccount[roomID] = content
			defaults.set(JSONValue.object(roomAccount).serialized(), forKey: Self.roomAccountKey)
		} else {
			account = content
			defaults.set(content.serialized(), forKey: Self.accountKey)
		}
		revision += 1
	}

	func clearAccount() {
		account = .object([:])
		roomAccount = [:]
		defaults.removeObject(forKey: Self.accountKey)
		defaults.removeObject(forKey: Self.roomAccountKey)
		revision += 1
	}

	static func deleteDevicePreferences(from defaults: UserDefaults) {
		for key in defaults.dictionaryRepresentation().keys where key == globalKey || key.hasPrefix(roomKeyPrefix) {
			defaults.removeObject(forKey: key)
		}
	}

	public func content(at level: PreferenceLevel, roomID: String? = nil) -> JSONValue {
		switch level {
		case .account: account
		case .device: device
		case .roomAccount: roomID.flatMap { roomAccount[$0] } ?? .object([:])
		case .roomDevice: roomID.flatMap { roomDevice[$0] } ?? .object([:])
		}
	}

	public func value(_ preference: Preference, at level: PreferenceLevel, roomID: String? = nil) -> JSONValue? {
		guard let value = content(at: level, roomID: roomID)[preference.rawValue], preference.isValid(value) else {
			return nil
		}
		return value
	}

	public func resolved(_ preference: Preference, roomID: String? = nil) -> JSONValue {
		resolved(preference, from: preference.levels, roomID: roomID)
	}

	/// The value that applies on the given level if it isn't overridden there.
	public func inherited(_ preference: Preference, at level: PreferenceLevel, roomID: String? = nil) -> JSONValue {
		resolved(preference, from: Array(preference.levels.prefix { $0 != level }), roomID: roomID)
	}

	private func resolved(_ preference: Preference, from levels: [PreferenceLevel], roomID: String?) -> JSONValue {
		for level in levels.reversed() where !level.isRoom || roomID != nil {
			if let value = value(preference, at: level, roomID: roomID) {
				return value
			}
		}
		return preference.defaultValue
	}

	public func bool(_ preference: Preference, roomID: String? = nil) -> Bool {
		resolved(preference, roomID: roomID).bool ?? false
	}

	public func string(_ preference: Preference, roomID: String? = nil) -> String {
		resolved(preference, roomID: roomID).string ?? ""
	}

	public func colors(_ preference: Preference, roomID: String? = nil) -> ThemeColors {
		ThemeColors(resolved(preference, roomID: roomID))
	}

	public func isHidden(_ filter: RoomFilter) -> Bool {
		filter.preferenceName.map(resolved(.hiddenPseudoSpaces).stringArray.contains) ?? false
	}

	public var visibleFilters: [RoomFilter] {
		RoomFilter.general.filter { !isHidden($0) }
	}

	/// Changes a device-level preference. Account-level ones have to go through `Client`.
	func setLocal(_ preference: Preference, _ value: JSONValue?, roomID: String?) {
		let key = roomID.map(Self.roomKey) ?? Self.globalKey
		let updated = content(at: roomID == nil ? .device : .roomDevice, roomID: roomID)
			.setting(preference.rawValue, value)
		if let roomID {
			roomDevice[roomID] = updated
		} else {
			device = updated
		}
		if updated.isEmptyObject {
			defaults.removeObject(forKey: key)
		} else {
			defaults.set(updated.serialized(), forKey: key)
		}
		revision += 1
	}
}
