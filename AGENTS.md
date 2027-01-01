# gomuks iOS
Native SwiftUI frontend for a remote gomuks backend. See [README.md](README.md) for requirements, building and the
directory structure.

The backend and gomuks web live in [gomuks/gomuks](https://github.com/gomuks/gomuks), usually cloned in `../gomuks`.
They're the reference for the protocol and for how features should behave:

* `pkg/hicli/jsoncmd/`: names, parameters and responses of all commands and events.
* `pkg/gomuks/`: the HTTP API (auth, SSE, media, uploads, URL previews).
* `web/src/api/`: the state store that `GomuksKit/Sources/GomuksKit/Store` mirrors.
* `web/src/ui/`: the UI. Check how web does something before designing it from scratch.

Don't work around backend bugs or missing backend features in the app without asking.

## Commands
```shell
# Unit tests, fast and don't need a simulator
(cd GomuksKit && swift test)

# Compile the app
xcodebuild build -project Gomuks.xcodeproj -scheme Gomuks \
  -destination 'generic/platform=iOS Simulator' CODE_SIGNING_ALLOWED=NO

# Tests for views, need a simulator but no backend
xcodebuild test -project Gomuks.xcodeproj -scheme Gomuks \
  -destination 'platform=iOS Simulator,name=iPhone 18 Pro' \
  -parallel-testing-enabled NO -collect-test-diagnostics never \
  -only-testing:GomuksTests

# One UI test, needs the environment variables listed in the README
xcodebuild test -project Gomuks.xcodeproj -scheme Gomuks \
  -destination 'platform=iOS Simulator,name=iPhone 18 Pro' \
  -parallel-testing-enabled NO -collect-test-diagnostics never \
  -only-testing:GomuksUITests/ScreenshotTests/testTimeline
```

* Redirect stdin from `/dev/null` and save the `xcodebuild` output to a file, as it's very long.
* Without `-collect-test-diagnostics never`, a crash in a UI test can make `xcodebuild` hang for a long time.
* Look at the screenshots after changing the UI. Passing UI tests don't mean that things are drawn correctly:
  elements can exist in the accessibility tree while being invisible.
* Check dark mode, large text and iPad too when changing layouts.

## Testing with a real account
* Only use a backend and room that the user has given for testing, and always set `GOMUKS_WRITE_ROOM`. It makes debug
  builds block commands that change anything outside that room, including read receipts and typing notifications.
  File uploads aren't covered by it.
* If a new command is read-only and doesn't start with `get_`, add it to `DebugWriteGuard` in `Client.swift`.
* Don't send messages in loops, homeservers have rate limits.
* Never commit credentials, server addresses, room IDs or recorded sync data.

## Architecture
* Logic that doesn't need UIKit or SwiftUI belongs in `GomuksKit` with a unit test. The app target is for views and
  platform APIs.
* `Client` owns the connection and wraps every backend command in a method. Views call those methods instead of
  `request` directly.
* `SessionManager` owns the list of backends and their sessions. Eager backends are connected whenever the app is active,
  lazy ones only while they're selected. `SessionManager.session(for:)` creates a session without connecting, which is
  enough for sending single commands from notification actions.
* `BackendConnection` is a protocol so that backends bundled in the app can be added later as another implementation and
  another case of `BackendProfile.Location`. Everything specific to HTTP belongs in `RemoteConnection`.
* All data of a backend must be stored in the locations from `BackendStorage`, and rooms must be identified with
  `RoomReference` outside of a session, as two backends can be in the same room. `BackendID.original` uses the same
  locations as versions that only supported one backend.
* Save the credentials of new logins with `BackendStorage.saveLogin`. Connections can outlive the backend they were created
  for, so they may only change credentials that are from the same login. `LoginStorageTests` covers this.
* `StateStore` and `RoomStore` are in-memory and main actor isolated. Only the room list is cached on disk, unless
  low bandwidth mode is disabled.
* `Session` holds everything for one backend, including navigation. Sheets are `Panel` values: add a case
  and handle it in `PanelView`. Run failable actions from views with `session.perform`, which shows an alert on errors.
* `RoomContext` is the UI state of one open room or thread: draft, reply, edit, attachment and scroll requests.
* Push notifications: `PushManager` registers the device to each backend with a separate key, which is also used for
  finding out which backend a push is from. `AppDelegate` handles notification actions and background pushes, and the
  `GomuksNotifications` extension decrypts and displays messages. The extension gets the credentials and the
  encryption key through a shared keychain group, and must stay below the 24 MB memory limit of the system.
* The `GomuksShare` extension only uses `BackendConnection`, not `Client`. `ShareSuggestions` saves a list of recent
  rooms of each backend for it in the shared keychain group. The room list doesn't include power levels, so the
  extension fetches them itself to hide read-only rooms, and remembers the result for the next time. `SharedContent`
  makes sure that files are only sent to the backend and type of room (encrypted or not) that they were uploaded for.
  The few files it needs from the app are listed as membership exceptions of the `Gomuks` folder in the project file.
* Sent messages are shown immediately using placeholders in `RoomStore`, which are replaced by the event from the response
  of the backend. `TimelineItem.id` stays the same, so use it instead of the row ID to identify rows. `MessageFlight`
  animates them from the composer to the timeline.
* Calls: `CallSession` in GomuksKit handles the state of one call with commands of the backend, which does everything related
  to Matrix. Media goes through the `MediaConnection` protocol, one for each SFU. `LiveKitConnection` in the app implements
  it. GomuksKit and the extensions must never depend on LiveKit.
* `CallManager` owns the current call and the ones that are ringing, for all backends. It keeps their backends connected in
  the background with `SessionManager.backendsWithCalls`. `SystemCalls` connects it to CallKit and PushKit, which aren't
  available in simulators and on Macs, where `IncomingCallBanner` is used instead.
* LaTeX is parsed and laid out by `GomuksKit/Math` using the STIX Two Math font that's included in the system. Formulas
  with unsupported commands are displayed as source code.
* `CommandInvocation` parses commands the same way as gomuks web, and shares its test data in `Resources/commands`. Commands
  from `Client.store.commands` are executed by the backend, except for the ones in `Session.runLocally`.
* Preferences use the same keys and defaults as web, except that low bandwidth mode is enabled by default. The default of
  `ctrlEnterSend` depends on the platform, like in web. Don't add one to `Preference` before something uses it.
* The bubble layout (`messageBubbles`, which web doesn't have) is another arrangement of the same parts in `EventRow`. It's
  only used in timelines, not in lists like pinned messages. Content that has its own background should use `MessageCard`, so
  that it isn't drawn twice inside a bubble. `MessageBubbleTests` renders all message types without a backend.
* `ios_theme_accent` and `ios_theme_background` contain a `light` and `dark` color, where a missing one means the default color.
  `Themed` applies them: the open room and its sheets use the colors of the room, everything else the global ones. Use the
  tint or `theme.accent` instead of `Color.accentColor`, which is always green, and `theme.onAccent` for content on top of it.
  Views that don't inherit the environment, like timeline rows and pushed views, need their own `Themed`.
* Message HTML comes from the backend's `sanitized_html`, and is parsed into `RichText` and rendered natively. Don't
  use web views.
* Macs run the iPad app ("Designed for iPad"), there's no Catalyst or native target. `Platform.isMac` enables interactions
  that need a pointer and a hardware keyboard, such as `TimelineHover`, which replaces swiping to reply and the reaction bar.
  iPads must keep working with touch, so don't enable them based on the size of the screen. Running on a Mac needs a
  signed build, but `GOMUKS_SIMULATE_MAC` enables the same things in the simulator.
* SwiftUI takes about 0.3 ms to lay out each image in a `Text`, so `ParagraphPart` separates long runs of custom emojis from
  the text and `ImageRunView` displays them using layers.
* Unsupported events must stay visible as hidden events rather than being dropped.
* Media isn't re-encoded in the app. Conversions are requested from the backend, and unplayable files can be shared.

## Pitfalls
* The timeline is an upside-down `UICollectionView`, so the newest message is at index 0 and the top of the content is
  the bottom of the screen. Rows are flipped back inside SwiftUI. Flipping the cell's `contentView` instead causes
  layout problems, and system features like scroll edge effects and context menu previews need
  special handling.
* Jumping to a message outside the live timeline sets `RoomStore.detached`, which `RoomView` shows in place of the live
  timeline until pagination reaches the newest message. Don't merge the two: they may have a gap between them.
* Jumps move the timeline instantly and `TimelineJump` slides it into place along with a snapshot of the old content. Don't
  use animated scrolling instead: the target offset isn't exact, as the heights of cells are estimates until displayed.
* `StableCell` and `redrawVisibleCells` in `TimelineView` work around UIKit and SwiftUI bugs: a crash from endless
  layout passes and new content in existing cells not being drawn. Don't remove them without testing both.
* System context menus can't contain custom views, so `ReactionBarOverlay` places the reactions on top of the menu in
  the window. The menu preview includes empty space for it on the opposite side of the message from where the menu opens,
  as the menu covers the other end of tall previews, and the bar finds its position by looking for the scaled copy of
  the preview that the system displays. Run `testReactionBar` and check the screenshots on new iOS versions.
* Expanding a `<details>` block resizes the timeline instantly and `TimelineResize` animates the other messages to their
  new places. Animating the actual layout would move the top of the message, as SwiftUI and UIKit aren't exactly in sync.
* Column widths of a split view aren't animatable, so `AnimatedColumnWidth` in `MainView` changes the width on every frame.
  Everything in the columns is laid out each time, so views that don't have to change size should have a fixed one.
  `CollapsibleSpaceList` has its own header, as toolbar items move separately from the column and are hidden in a menu when
  it's narrow. It isn't a `List`, so that the icons stay in place and the edge of the column covers the rest of the rows.
* Truncated text is only as wide as the characters that fit, so a view that hugs it changes size in steps and jitters when
  the width of the column changes. `WidthLimit` in `RoomView` uses the entire width instead.
* Some modifiers are too slow for list and timeline rows: dialogs and alerts have to be attached to the list instead, and
  `Text.LayoutKey` must only be read for messages that need it. Cells must always be reused for the same type of content.
* Use `Animation.keyboard` for anything that changes the height of the composer. It often changes along with the
  keyboard, and the timeline flashes in the wrong position if the animations of the two don't match.
* `RoomListView` keeps showing old rooms while scrolling or covered by another screen, as updating it causes stutters.
* Build backend URLs with `RemoteConnection.url(_:query:)`. Go drops query parameters with an unencoded `;`, which
  `URLComponents` doesn't escape.
* The main thread only has 1 MB of stack on devices, but 8 MB in the simulator. `Text` values and views are resolved
  recursively, so nesting them based on message content can crash. `MessageLimitTests` covers this with a limited stack.
* A `TextRenderer` with display padding wraps text at a different width than `Text.LayoutKey` and the measured size, which
  puts spoilers in the wrong place.
* `Text(date, format:)` ignores the time zone of the format. Use `Text(date.formatted(format))` for other time zones.
* SwiftUI and TextKit 2 don't draw text at all if it's too large, and a `Text` with hundreds of interpolated parts is
  empty. Neither logs an error.
* Donated interactions can't be listed, and the ones from old versions don't have a group. `SessionManager` deletes all of
  them before adding a second backend, so that removing a backend doesn't have to affect the others.
* The simulator doesn't have the bugs of UIKit on Macs, even with `GOMUKS_SIMULATE_MAC`: sheets of the split view don't
  inherit observable objects, toolbar buttons only display images, and the drop interaction that collection views have by
  default blocks the ones behind it. A temporary Mac Catalyst build of a copy of the project has the same bugs and doesn't
  need a signing identity.
* Media players can't use the auth cookie, so they need the URL from `playableMediaURL`.
* LiveKit starts sending tracks before encrypting them, so `EncryptionGate` replaces media with silence and black frames until
  the encryption is known to work. Everything that's published must go through it, including new types of tracks.
* LiveKit unpublishes all tracks and publishes them again when it reconnects fully, and muting by source does nothing in
  between. Only stop media using the tracks in `LiveKitConnection.localTracks`.
* Pushes can arrive before the invite has been synced, and `rtc_join` starts a new call if there isn't one. Use
  `CallManager.inviteState` to find out whether an invite is still active.
* `didReceiveIncomingPushWith` must report a call to CallKit right away, whatever the push contains, or the system terminates
  the app and eventually stops sending pushes. Don't add anything asynchronous or an early return before it.
* CallKit activates the audio session of calls, so nothing else may change it while `CallAudio.isInUse` is true.
* Simulators send a test pattern instead of the camera and screen. `GOMUKS_SIMULATE_MICROPHONE` replaces the microphone with
  a tone, as LiveKit fails without an input device, but nothing is played then.
* `xcrun simctl push` displays notifications without running the service extension, so changes to it have to be tested
  with real pushes. Notification permission isn't requested when logging in with the UI test environment variables.
* Keyboard shortcuts in sheets only work while something in the sheet is focused, and never on toolbar buttons. Use
  `dialogKeys` for closing with escape.
* Columns of a split view can have a compact size class on iPad. Read `horizontalSizeClass` in `MainView` instead.
* User-installed root certificates must keep working, so don't replace the default server trust evaluation.
* The project file uses synchronized folders, which means new files don't need to be added to it.
* The team ID belongs in the ignored `Local.xcconfig`, never in the project file.
* `CZstd/zstddeclib.c` is generated, see the readme next to it. Don't edit it, and don't add other dependencies
  without asking.

## Code style
* Swift 6 with strict concurrency, tabs for indentation and lines of at most about 120 characters.
* Don't write comments that repeat what the code says. Comments are for things that aren't obvious from the code, like
  the reason for a workaround.
* Prefer system components, SF Symbols and semantic colors over custom ones. Icon-only buttons need a label for
  VoiceOver.
* Commit messages use the format `area: description`, where the area is usually a directory or file name in lower
  case, like `timeline: fix scroll anchoring`. Changes in GomuksKit use `kit`.
