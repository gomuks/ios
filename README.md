# gomuks iOS
A native iOS and iPadOS frontend for [gomuks](https://github.com/gomuks/gomuks).

Testflight: <https://testflight.apple.com/join/4KKmGSqm>

Requires iOS 26 or higher. Currently only supports remote backends, so you need
to have a backend running somewhere already. Connecting to multiple backends at
once is also supported. Embedded backends will be added in the future.

## AI warning
Unlike the backend and web frontend, this is a write-only project.
The code should not be read by humans.

Everything below this line is also AI-generated.

---

## Requirements
* A gomuks backend that has already been logged into Matrix and verified using another frontend.
* iOS or iPadOS 26 or higher. The iPad app can also be used on Macs with Apple silicon.
* Xcode 27 for building.

HTTPS is required except for `.local` domains, unqualified host names and IP addresses in the local network.
Self-signed certificates and custom CAs work as long as the root certificate is installed on the device and enabled
in Settings → General → About → Certificate Trust Settings.

## Building
Create `Local.xcconfig` in the root of the repository with your team ID, then open `Gomuks.xcodeproj` and run.
Don't choose the team in Xcode's signing settings, as that would save it in the project file.

```
DEVELOPMENT_TEAM = ABCDE12345
```

### Push notifications
Pushes are sent by the backend through `push.gomuks.app`, which only has keys for the official bundle ID. The content
is encrypted, so the gateway and Apple only see that there's a new message. Builds with another bundle ID need their own
[push gateway](https://github.com/gomuks/push), and `pushGateway` in `Client.swift` has to be changed to its address.

### TestFlight
GitLab CI uploads tags and every push to the main branch to TestFlight automatically. It needs a macOS runner with Xcode
and the following variables:

* `APPLE_API_KEY_PATH`: App Store Connect API key with the Admin role, as a file variable.
* `APPLE_API_KEY_ID` and `APPLE_API_ISSUER`: identifiers of the key.
* `APPLE_TEAM_ID`: the developer team ID.

### Calls
Calls use MatrixRTC with [LiveKit](https://github.com/livekit/client-sdk-swift), which is only linked to the app itself.
They need a backend that has the `rtc_*` commands, and a homeserver that supports sticky events (MSC4354), delayed events
(MSC4140) and getting LiveKit tokens (MSC4195). The call button is hidden if the backend or permissions don't allow it.
Incoming calls ring in direct chats. They're sent as VoIP pushes, which the push gateway has to support.

## Structure
* `GomuksKit` is a Swift package with everything that doesn't depend on UIKit: the backend connection, state store,
  preferences, HTML parser, LaTeX renderer and timeline logic. Its tests can be run on macOS with `swift test`.
* `Gomuks` is the app itself. It's mostly SwiftUI, with a flipped `UICollectionView` for the timeline.
* `GomuksNotifications` is the notification service extension, which decrypts pushes before they're displayed.
* `GomuksShare` is the share extension for sending text, links and files from other apps.
* `GomuksTests` lays out messages at the size and nesting limits and in the bubble layout, and tests switching between
  backends, dropping files and calls. It runs inside the app, but doesn't need a backend.
* `GomuksUITests` walks through the app using a real backend and takes screenshots.

### UI tests
The tests log into a real backend and send messages to the room specified in the environment.

```shell
export TEST_RUNNER_GOMUKS_SERVER=https://gomuks.example.com
export TEST_RUNNER_GOMUKS_USERNAME=user
export TEST_RUNNER_GOMUKS_PASSWORD=password
export TEST_RUNNER_GOMUKS_WRITE_ROOM='!room:example.com'
export TEST_RUNNER_GOMUKS_ROOM_NAME='Test room'
export TEST_RUNNER_GOMUKS_SCREENSHOT_DIR=/tmp/screenshots
xcodebuild test -project Gomuks.xcodeproj -scheme Gomuks -destination 'platform=iOS Simulator,name=iPhone 18 Pro' \
  -only-testing:GomuksUITests
```

`testMultipleBackends` also needs a second backend in `TEST_RUNNER_GOMUKS_SECOND_SERVER`,
`TEST_RUNNER_GOMUKS_SECOND_USERNAME` and `TEST_RUNNER_GOMUKS_SECOND_PASSWORD`. It doesn't send any messages. Backends added
in the app are removed whenever it's launched with the environment variables above.

`testDesktopInteraction` enables the interactions for Macs in an iPad simulator using `GOMUKS_SIMULATE_MAC`, which any debug
build supports. It needs a hardware keyboard, so Device Hub has to be opened right after booting the simulator.
`FileDropTests/testPastingFiles` is skipped unless `TEST_RUNNER_GOMUKS_SIMULATE_MAC` is set.

`testCall` starts a call in the room using a test pattern and tone. It needs microphone access, which can be granted with
`xcrun simctl privacy booted grant microphone app.gomuks.ios`.

`CallMediaTests` sends encrypted media between participants using two local LiveKit servers, and is skipped without them.
The second one needs a config with different ports.

```shell
livekit-server --dev
export TEST_RUNNER_GOMUKS_LIVEKIT_SERVERS=ws://127.0.0.1:7880,ws://127.0.0.1:7890
```

Debug builds block all commands that change something outside `GOMUKS_WRITE_ROOM` when it's set.
Some tests expect specific messages to exist in the room. `testMediaLinks` needs a space-separated list of `mxc://` URIs in
`TEST_RUNNER_GOMUKS_MEDIA_LINKS`.
