# Build Agent Engine Yourself

## A practical Swift and Xcode tutorial for a native macOS menu-bar app

> **Current design revision:** Keep the menu-bar icon and menu static. Do not implement blinking or color in `IndicatorLabel`; attention feedback belongs to the floating agent list widget (Milestone 4A), which lists every session and shows a blinking dot on the ones that need you. The earlier traffic-light Stoplight design and the “Add blinking” section are historical—skip them.

This tutorial turns the Agent Engine implementation plan into a learning path. You will build the application yourself in small working slices. Each slice introduces only a few Swift or macOS concepts, ends with a testable result, and should be committed before you continue.

The tutorial assumes you are learning Swift and Xcode. Do not try to type the entire application before running it. Build, run, inspect, and test after every small change.

## 1. What you are building

Agent Engine observes local AI coding-agent events and displays their state in the macOS menu bar.

```text
Codex CLI or Claude Code
        ↓ provider hook
agent-engine-notify helper
        ↓ normalized local event
SessionStore
        ↓
menu-bar icon, session list, and notification
```

The first supported providers are:

- Codex CLI through its `notify` command.
- Claude Code through lifecycle and notification hooks.

Terminal, iTerm2, Cursor, and VS Code are initially focus targets. Finding one of these apps does not mean its built-in AI agent is connected.

## 2. How to use this tutorial

For every milestone:

1. Read the goal and concepts first.
2. Create the listed files yourself in Xcode.
3. Type the code instead of pasting everything blindly.
4. Use autocomplete to inspect types and available APIs.
5. Build with **Command-B** after each file.
6. Run with **Command-R** when the build succeeds.
7. Run tests with **Command-U**.
8. Do the checkpoint before continuing.
9. Commit the milestone.

When an error appears, read the first compiler error before the later ones. A single missing brace or wrong type often creates many secondary errors.

## 3. Your current project

The Xcode project already exists at:

```text
AgentEngine/AgentEngine.xcodeproj
```

It currently contains the standard SwiftUI `WindowGroup` and “Hello, world!” view. The project deployment target is currently `macOS 26.2`, while the product plan targets macOS 14.

In Xcode:

1. Open `AgentEngine.xcodeproj`.
2. Select the blue **AgentEngine** project in the navigator.
3. Select the **AgentEngine** application target.
4. Open **General → Minimum Deployments**.
5. Choose `macOS 14.0` if you want the planned compatibility. Leave the current target only if this is a private build for your current Mac.
6. Select the **AgentEngine** scheme and **My Mac** destination.
7. Press **Command-B**.

Do not create another nested Xcode project.

### Useful Xcode areas

| Area | Shortcut | Purpose |
| --- | --- | --- |
| Project navigator | Command-1 | Files and groups |
| Issue navigator | Command-5 | Build errors and warnings |
| Debug console | Shift-Command-Y | Logs and runtime errors |
| Inspector | Option-Command-0 | Target membership and file settings |
| Build | Command-B | Compile without launching |
| Run | Command-R | Build and launch |
| Test | Command-U | Run the test target |
| Stop | Command-. | Stop the running app |

## 4. Swift concepts you will use

You do not need all of Swift before starting. Learn these ideas as they appear:

- A `struct` is a value. Views, events, and session records are good structs.
- An `enum` defines a closed set of valid states.
- A `class` has identity and can own changing shared state.
- A `protocol` specifies behavior without choosing one implementation.
- `Codable` converts Swift values to and from JSON.
- An optional such as `String?` may contain a value or `nil`.
- `async` marks work that may suspend without blocking the UI.
- `throws` means a function can fail with an error the caller must handle.
- `@MainActor` confines UI-owned state to the main thread.
- `@Published` tells SwiftUI to redraw when a property changes.
- Dependency injection means passing a service into an object rather than creating hidden global state.

When unfamiliar syntax appears, Option-click it in Xcode to open Quick Help.

---

# Milestone 0 — Establish a clean baseline

## Goal

Build and test the starter project before changing its architecture.

## Steps

1. Run the starter app with **Command-R**.
2. Run its tests with **Command-U**.
3. Open **Source Control → Commit** and inspect the files that will be committed.
4. Commit the generated project separately:

```bash
git commit -m "chore: initialize macOS SwiftUI project"
```

Do not include DerivedData, user interface state, or `xcuserdata`.

## Checkpoint

- The app launches.
- The test target runs.
- `git status` shows only changes you understand.

## If Command-U fails during CodeSign

The app and both test bundles must have a usable Debug signing configuration before XCTest can launch them. `Command CodeSign failed with a nonzero exit code` is only a summary; open the Report navigator with **Command-9**, select the failed test action, expand **CodeSign**, and read the first specific signing error.

If Xcode reports that no Mac Development certificate with a private key exists:

1. Open **Xcode → Settings → Accounts**.
2. Add or select your Apple ID and development team.
3. Choose **Manage Certificates…** and create an Apple Development or Mac Development certificate if none is available.
4. Select the blue AgentEngine project, then the **AgentEngine** target.
5. In **Signing & Capabilities**, enable **Automatically manage signing** and choose that team.
6. Repeat the same team selection for **AgentEngineTests** and **AgentEngineUITests**.
7. Choose **Product → Clean Build Folder** while holding Option, then run **Command-U** again.

A paid Apple Developer Program membership is not required for a personal local build. If you intentionally do not want to use an Apple account, configure every Debug target consistently for local/ad-hoc signing using **Sign to Run Locally** instead of leaving a development team selected without its certificate.

## What you learned

You learned the basic build-run-test loop. This loop is more important than writing code quickly.

---

# Milestone 1 — Model the domain before the interface

## Goal

Represent providers, events, sessions, and states as Swift values.

## Create groups and files

In the project navigator, right-click the application group and create:

```text
App/
Domain/
Services/
Integrations/
UI/MenuBar/
UI/Settings/
```

Create the following Swift files in `Domain`:

```text
ProviderID.swift
AgentState.swift
AgentEvent.swift
AgentSession.swift
```

Ensure the **AgentEngine** target is checked in each file's Target Membership inspector.

## ProviderID.swift

Use a string-backed type instead of a provider enum. New providers can then be represented without changing a central switch everywhere.

```swift
import Foundation

struct ProviderID: RawRepresentable, Codable, Hashable, Sendable {
    let rawValue: String

    init(rawValue: String) {
        self.rawValue = rawValue
    }

    static let codex = ProviderID(rawValue: "codex")
    static let claude = ProviderID(rawValue: "claude")
}
```

## AgentState.swift

```swift
import Foundation

enum AgentSessionState: String, Codable, Sendable {
    case idle
    case running
    case waiting
    case approvalRequired = "approval_required"
    case failed
    case disconnected
}

enum AttentionReason: String, Codable, Sendable {
    case question
    case approval
    case turnCompleted = "turn_completed"
    case taskCompleted = "task_completed"
    case error
    case unknown
}
```

## AgentEvent.swift

```swift
import Foundation

enum AgentEventType: String, Codable, Sendable {
    case sessionStarted = "session_started"
    case workStarted = "work_started"
    case progress
    case attentionRequired = "attention_required"
    case approvalRequired = "approval_required"
    case turnCompleted = "turn_completed"
    case failed
    case sessionEnded = "session_ended"
    case handled
}

struct TerminalContext: Codable, Equatable, Sendable {
    var applicationBundleID: String?
    var tty: String?
}

struct AgentEvent: Codable, Identifiable, Sendable {
    let schemaVersion: Int
    let id: UUID
    let providerID: ProviderID
    let type: AgentEventType
    let reason: AttentionReason?
    let externalSessionID: String
    let projectName: String
    let workingDirectory: String?
    let terminalContext: TerminalContext?
    let timestamp: Date
}
```

## AgentSession.swift

Provider-owned session IDs are not globally unique. Combine the provider and external ID.

```swift
import Foundation

struct SessionKey: Hashable, Codable, Sendable {
    let providerID: ProviderID
    let externalSessionID: String
}

struct AgentSession: Identifiable, Codable, Equatable, Sendable {
    let id: SessionKey
    var projectName: String
    var workingDirectory: String?
    var state: AgentSessionState
    var attentionReason: AttentionReason?
    var terminalContext: TerminalContext?
    var createdAt: Date
    var updatedAt: Date
    var waitingSince: Date?
    var lastEventID: UUID?
}
```

## Exercise

Create two mock sessions in a preview or temporary test: one Codex session and one Claude session with the same external ID. Confirm that their `SessionKey` values are different.

## Checkpoint

- The application builds.
- Every domain type is `Codable`.
- Codex and Claude can have identical external IDs without colliding.

## What you learned

You used structs for data, enums for valid states, optionals for unavailable metadata, and compound identity for data owned by different systems.

---

# Milestone 2 — Build a pure state engine with tests

## Goal

Convert incoming events into session states without involving SwiftUI, files, or sockets.

Pure functions are easier to reason about because the same input always produces the same output.

## Create StateReducer.swift

Create it in `Services`:

```swift
import Foundation

struct StateReducer {
    func reduce(_ existing: AgentSession?, event: AgentEvent) -> AgentSession {
        let key = SessionKey(
            providerID: event.providerID,
            externalSessionID: event.externalSessionID
        )

        var session = existing ?? AgentSession(
            id: key,
            projectName: event.projectName,
            workingDirectory: event.workingDirectory,
            state: .idle,
            attentionReason: nil,
            terminalContext: event.terminalContext,
            createdAt: event.timestamp,
            updatedAt: event.timestamp,
            waitingSince: nil,
            lastEventID: nil
        )

        session.projectName = event.projectName
        session.workingDirectory = event.workingDirectory
        session.terminalContext = event.terminalContext
        session.updatedAt = event.timestamp
        session.lastEventID = event.id

        switch event.type {
        case .sessionStarted:
            session.state = .idle
        case .workStarted, .progress:
            session.state = .running
            session.attentionReason = nil
            session.waitingSince = nil
        case .attentionRequired, .turnCompleted:
            session.state = .waiting
            session.attentionReason = event.reason ?? .unknown
            session.waitingSince = event.timestamp
        case .approvalRequired:
            session.state = .approvalRequired
            session.attentionReason = .approval
            session.waitingSince = event.timestamp
        case .failed:
            session.state = .failed
            session.attentionReason = .error
            session.waitingSince = nil
        case .sessionEnded, .handled:
            session.state = .idle
            session.attentionReason = nil
            session.waitingSince = nil
        }

        return session
    }
}
```

Later you may decide that `sessionEnded` removes a session instead of retaining it as idle. Keep deletion policy in `SessionStore`, not in the reducer.

## Create StateAggregator.swift

```swift
struct StateAggregator {
    func globalState<S: Sequence>(for sessions: S) -> AgentSessionState
    where S.Element == AgentSession {
        sessions.map(\.state).max(by: { priority($0) < priority($1) }) ?? .idle
    }

    private func priority(_ state: AgentSessionState) -> Int {
        switch state {
        case .idle: 0
        case .disconnected: 1
        case .running: 2
        case .failed: 3
        case .waiting: 4
        case .approvalRequired: 5
        }
    }
}
```

This makes the intended priority explicit:

```text
Approval > Waiting > Failed > Running > Disconnected > Idle
```

## Write tests first for the important rules

Open `AgentEngineTests/AgentEngineTests.swift`. Delete the generated `testExample`, `testPerformanceExample`, `setUpWithError`, and `tearDownWithError` methods; none are needed yet.

The `makeSession` and `makeEvent` names below are not XCTest or application APIs. They are small **test fixture factories** that you create yourself. Put them in a `private extension` at the bottom of the test file. Keeping them in the test target prevents production code from acquiring test-only conveniences.

Start with this complete file:

```swift
import Foundation
import XCTest
@testable import AgentEngine

@MainActor
final class AgentEngineTests: XCTestCase {
    func testTurnCompletedChangesRunningSessionToWaiting() {
        let running = makeSession(state: .running)
        let event = makeEvent(type: .turnCompleted)

        let result = StateReducer().reduce(running, event: event)

        XCTAssertEqual(result.state, .waiting)
        XCTAssertEqual(result.waitingSince, event.timestamp)
    }

    func testApprovalHasPriorityOverRunning() {
        let sessions = [
            makeSession(state: .running),
            makeSession(state: .approvalRequired)
        ]

        XCTAssertEqual(
            StateAggregator().globalState(for: sessions),
            .approvalRequired
        )
    }
}

private extension AgentEngineTests {
    func makeSession(
        state: AgentSessionState,
        providerID: ProviderID = .codex,
        externalSessionID: String = "test-session",
        timestamp: Date = Date(timeIntervalSince1970: 1_700_000_000)
    ) -> AgentSession {
        let needsAttention = state == .waiting || state == .approvalRequired

        return AgentSession(
            id: SessionKey(
                providerID: providerID,
                externalSessionID: externalSessionID
            ),
            projectName: "Test Project",
            workingDirectory: "/tmp/test-project",
            state: state,
            attentionReason: needsAttention ? .unknown : nil,
            terminalContext: nil,
            createdAt: timestamp,
            updatedAt: timestamp,
            waitingSince: needsAttention ? timestamp : nil,
            lastEventID: nil
        )
    }

    func makeEvent(
        type: AgentEventType,
        providerID: ProviderID = .codex,
        externalSessionID: String = "test-session",
        reason: AttentionReason? = nil,
        timestamp: Date = Date(timeIntervalSince1970: 1_700_000_100)
    ) -> AgentEvent {
        AgentEvent(
            schemaVersion: 1,
            id: UUID(),
            providerID: providerID,
            type: type,
            reason: reason,
            externalSessionID: externalSessionID,
            projectName: "Test Project",
            workingDirectory: "/tmp/test-project",
            terminalContext: nil,
            timestamp: timestamp
        )
    }
}
```

`@testable import AgentEngine` lets the test target access the app module's internal types. `@MainActor` matches the current Xcode project's default actor isolation. The fixed dates make failures reproducible; using `Date.now` in a unit-test fixture can make time assertions unpredictable.

When many test files need the same factories, move them into a test-only `TestFixtures.swift` file and include that file in **AgentEngineTests** target membership only.

Add tests for every row of the transition table. Test behavior, not implementation details.

## Checkpoint

- All transition tests pass with **Command-U**.
- Aggregation works regardless of session array order.
- No test needs to launch the application.

## What you learned

You separated business rules from UI code and used unit tests as executable examples of expected behavior.

---

# Milestone 3 — Create the reactive session store

## Goal

Own all live sessions in one main-thread object and reject duplicates and stale events.

## Create SessionStore.swift

```swift
import Combine
import Foundation

@MainActor
final class SessionStore: ObservableObject {
    @Published private(set) var sessions: [SessionKey: AgentSession] = [:]
    @Published private(set) var indicatorTick = Date()

    private var indicatorTimer: Timer?

    init() {
        indicatorTimer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
            self?.indicatorTick = Date()
        }
    }

    deinit {
        indicatorTimer?.invalidate()
    }

    private var acceptedEventIDs = Set<UUID>()
    private let reducer = StateReducer()
    private let aggregator = StateAggregator()

    var sortedSessions: [AgentSession] {
        sessions.values.sorted { $0.updatedAt > $1.updatedAt }
    }

    var globalState: AgentSessionState {
        aggregator.globalState(for: sessions.values)
    }

    func receive(_ event: AgentEvent) {
        guard event.schemaVersion == 1 else { return }
        guard !acceptedEventIDs.contains(event.id) else { return }

        let key = SessionKey(
            providerID: event.providerID,
            externalSessionID: event.externalSessionID
        )

        if let current = sessions[key], event.timestamp < current.updatedAt {
            return
        }

        acceptedEventIDs.insert(event.id)
        sessions[key] = reducer.reduce(sessions[key], event: event)
    }

    func markHandled(_ key: SessionKey) {
        guard var session = sessions[key] else { return }
        session.state = .idle
        session.attentionReason = nil
        session.waitingSince = nil
        session.updatedAt = .now
        sessions[key] = session
    }
}
```

An ever-growing event-ID set would consume memory. Before release, retain only a bounded recent set or persist the latest IDs per session.

## Add store tests

Test:

- The same event ID is applied once.
- An older event cannot overwrite a newer state.
- Codex and Claude sessions coexist.
- Mark handled clears attention immediately.

## Checkpoint

- Store tests pass.
- The store changes only on `MainActor`.
- Views will not need to know transition rules.

## What you learned

`ObservableObject` publishes changes to SwiftUI, while `private(set)` prevents outside code from replacing the session dictionary directly.

---

# Milestone 4 — Replace the window with a menu-bar app

## Goal

Display mock sessions and global state through `MenuBarExtra`.

Apple documents `MenuBarExtra` as a persistent menu-bar scene and recommends `LSUIElement` for utilities that should not appear in the Dock.

## Update AgentEngineApp.swift

Move this file into the `App` group and replace `WindowGroup`:

```swift
import SwiftUI

@main
struct AgentEngineApp: App {
    @StateObject private var store = SessionStore()

    var body: some Scene {
        MenuBarExtra {
            MenuContentView()
                .environmentObject(store)
        } label: {
            IndicatorLabel(state: store.globalState)
        }
        .menuBarExtraStyle(.window)

        Settings {
            SettingsView()
        }
    }
}
```

Delete `ContentView.swift` only after no code refers to it.

## Add LSUIElement

Select the app target, open **Info**, add:

```text
Application is agent (UIElement) = YES
```

This corresponds to `LSUIElement = true`. During debugging, temporarily set it to `NO` if losing the Dock icon makes the app difficult to stop or reopen.

## Create IndicatorLabel.swift

Start with SF Symbols. Custom engine artwork can come later.

```swift
import SwiftUI

struct IndicatorLabel: View {
    let state: AgentSessionState

    var body: some View {
        Image(systemName: symbolName)
            .accessibilityLabel(accessibilityText)
    }

    private var symbolName: String {
        switch state {
        case .idle: "circle.dotted"
        case .running: "gearshape"
        case .waiting: "exclamationmark.triangle"
        case .approvalRequired: "exclamationmark.octagon"
        case .failed: "xmark.octagon"
        case .disconnected: "bolt.slash"
        }
    }

    private var accessibilityText: String {
        "Agent Engine: \(state.rawValue)"
    }
}
```

Do not depend on color alone. macOS may render status-item template imagery monochromatically.

## Create MenuContentView.swift

Render `store.sortedSessions` with a `ForEach`. Each row should show:

- Provider name.
- Project name.
- State as text.
- Waiting duration.
- Open button.
- Mark handled button.

Begin with this compiling version, then extract `SessionRow` when the view becomes larger:

```swift
import AppKit
import SwiftUI

struct MenuContentView: View {
    @EnvironmentObject private var store: SessionStore

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Agent Engine")
                .font(.headline)

            if store.sortedSessions.isEmpty {
                Text("No agent sessions")
                    .foregroundStyle(.secondary)
            } else {
                ForEach(store.sortedSessions) { session in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(session.projectName)
                            .fontWeight(.semibold)
                        Text("\(session.id.providerID.rawValue) · \(session.state.rawValue)")
                            .font(.caption)
                            .foregroundStyle(.secondary)

                        HStack {
                            Button("Open") {
                                // Add SessionFocusService in Milestone 11.
                            }
                            Button("Mark handled") {
                                store.markHandled(session.id)
                            }
                        }
                    }

                    Divider()
                }
            }

            SettingsLink {
                Label("Settings…", systemImage: "gearshape")
            }

            Button("Quit") {
                NSApplication.shared.terminate(nil)
            }
        }
        .padding()
        .frame(width: 320)
    }
}
```

Create a minimal `SettingsView.swift` so the `Settings` scene compiles:

```swift
import SwiftUI

struct SettingsView: View {
    @AppStorage("indicator.blinkingEnabled") private var blinkingEnabled = true

    var body: some View {
        Form {
            Toggle("Blink when attention is required", isOn: $blinkingEnabled)
        }
        .padding()
        .frame(width: 420)
    }
}
```

## Add mock events

Under `#if DEBUG`, add buttons that send mock Running, Waiting, Approval, and Failed events through the real `SessionStore.receive` method. Avoid a separate mock-only state path; you want the prototype to exercise production logic.

Create `DebugEventFactory.swift` and give it only the application target membership:

```swift
#if DEBUG
import Foundation

extension AgentEvent {
    static func mock(
        type: AgentEventType,
        providerID: ProviderID = .codex,
        sessionID: String = "demo-session"
    ) -> AgentEvent {
        AgentEvent(
            schemaVersion: 1,
            id: UUID(),
            providerID: providerID,
            type: type,
            reason: type == .approvalRequired ? .approval : .turnCompleted,
            externalSessionID: sessionID,
            projectName: "Demo Project",
            workingDirectory: nil,
            terminalContext: nil,
            timestamp: .now
        )
    }
}
#endif
```

Insert debug buttons in `MenuContentView` above `SettingsLink`:

```swift
#if DEBUG
HStack {
    Button("Run") { store.receive(.mock(type: .workStarted)) }
    Button("Wait") { store.receive(.mock(type: .attentionRequired)) }
    Button("Approve") { store.receive(.mock(type: .approvalRequired)) }
    Button("Fail") { store.receive(.mock(type: .failed)) }
}
#endif
```

## Milestone 4A — Add the floating agent list widget (current design)

The menu-bar label is deliberately static. A menu-bar extra may recreate its label view, so it is not a dependable animation surface. Build the always-visible surface as a separate borderless `NSPanel` that lists every agent session, so several concurrent agents stay distinguishable.

### 1. Extend the session model

In `AgentSession.swift`, add a flag for "the user has seen this" and a helper for states that need the user:

```swift
var isAcknowledged = false

var needsAction: Bool {
    state == .waiting || state == .approvalRequired || state == .failed
}
```

In `StateReducer`, set `session.isAcknowledged = false` for every event so a new question blinks again. In `SessionStore`, add `acknowledge(_:)`, remove a session when `session_ended` arrives (remember its end time so late events cannot resurrect it), and sort sessions by `createdAt` so rows do not jump around.

### 2. Create `SessionFocusService.swift`

The service activates the terminal named by the event's bundle ID, but only if it is in an internal allowlist—event payloads are untrusted. If the app is unknown or not installed, it opens the working directory instead. Use `NSRunningApplication.runningApplications(withBundleIdentifier:)` and `activate()`, or `NSWorkspace.openApplication(at:configuration:)` when the app is not running.

### 3. Create `SessionWidgetController.swift`

The controller owns a `.borderless, .nonactivatingPanel` `NSPanel` at `.floating` level. Host `SessionWidgetView` in an `NSHostingController` with `sizingOptions = [.preferredContentSize]` so the panel grows and shrinks with the list. Because AppKit keeps the bottom-left origin when a window resizes, observe `NSWindow.didResizeNotification` and re-pin the panel to the top-right of `screen.visibleFrame`.

Create the controller once in `AgentEngineApp.init()` and pass it the store. Inside, combine `store.$sessions` with the `widget.visible` user default to show the panel only when there are sessions and the user has not hidden it. This avoids wiring updates through the menu-bar label.

### 4. Create `SessionWidgetView.swift`

Create it in `UI/Widget`. A `VStack` of rows inside a `RoundedRectangle` with `.regularMaterial`. Each row is a plain `Button` showing the provider icon (template image), the project name, and `Provider · Status`. When `session.needsAction`, add a small trailing dot: orange for waiting/approval, red for failed. The dot blinks with a `.task(id:)` loop that toggles opacity every 650 ms, and stays steady when the session is acknowledged or Reduce Motion is on. Clicking a row calls the focus service and `store.acknowledge(session.id)`.

### 5. Test the widget

Run the app and use the Codex and Claude debug rows in the menu. Start both, then send **Wait** to one and **Fail** to the other: two rows appear, each with its own dot. Click a row: its terminal comes to the front and the dot stops blinking. Send **Run** to it and the dot disappears; **End** removes the row, and the panel hides when no sessions remain. Confirm the menu-bar symbol never animates, then enable Reduce Motion and repeat.

## Add blinking (historical menu-bar experiment — skip)

Keep the animation clock in `SessionStore`, which lives for the lifetime of the app. This avoids relying on local `@State` in a `MenuBarExtra` label, which can be recreated by SwiftUI.

Replace `IndicatorLabel.swift` with:

```swift
import Foundation
import SwiftUI

struct IndicatorLabel: View {
    let state: AgentSessionState
    let tick: Date

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage("indicator.blinkingEnabled") private var blinkingEnabled = true
    var body: some View {
        indicatorImage.opacity(opacity(at: tick))
    }

    private var blinkInterval: TimeInterval {
        switch state {
        case .waiting: return 0.65
        case .approvalRequired: return 0.30
        default: return 0
        }
    }

    private var shouldBlink: Bool {
        blinkingEnabled && !reduceMotion && blinkInterval > 0
    }

    private func opacity(at date: Date) -> Double {
        guard shouldBlink else { return 1.0 }
        let cycle = blinkInterval * 2
        let phase = date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: cycle)
        let normalized = phase < blinkInterval ? phase / blinkInterval : (cycle - phase) / blinkInterval
        return 0.2 + (0.8 * normalized)
    }

    private var indicatorImage: some View {
        Image(systemName: symbolName)
            .accessibilityLabel(accessibilityText)
    }

    private var symbolName: String {
        switch state {
        case .idle:
            return "circle.dotted"
        case .running:
            return "gearshape"
        case .waiting:
            return "exclamationmark.triangle"
        case .approvalRequired:
            return "exclamationmark.octagon"
        case .failed:
            return "xmark.octagon"
        case .disconnected:
            return "bolt.slash"
        }
    }

    private var accessibilityText: String {
        "Agent Engine: \(state.rawValue)"
    }
}
```

The intervals mean:

- Waiting interval: `0.65` seconds.
- Approval interval: `0.30` seconds.
- Other states: no task and always visible.

`SessionStore` publishes a clock tick every `0.1` seconds. The label derives a smooth opacity from the tick and the state interval. The off phase uses opacity `0.2` instead of completely hiding the item, so the menu-bar control remains discoverable.

Both `SettingsView` and `IndicatorLabel` must use the exact same `@AppStorage` key:

```swift
@AppStorage("indicator.blinkingEnabled") private var blinkingEnabled = true
```

The Swift property name may technically differ, but using the same spelling avoids confusion. Changing the toggle writes to `UserDefaults`; SwiftUI observes the key and redraws the indicator.

`@Environment(\.accessibilityReduceMotion)` reads the system setting from **System Settings → Accessibility → Display → Reduce motion**. When it is enabled, `activeBlinkInterval` returns `nil`, producing a full-strength static warning. Never hide the warning entirely as the accessibility fallback.

To test:

1. Run the app and choose the Debug **Wait** button. The triangle should alternate every 0.65 seconds.
2. Choose **Approve**. The octagon should alternate every 0.30 seconds.
3. Choose **Run** or **Fail**. The symbol should remain static.
4. Open Settings and disable blinking. Waiting and Approval should become static immediately.
5. Re-enable blinking, then enable macOS Reduce Motion. The warning should remain static even though the app preference allows blinking.

Keep the accessibility label independent of the on/off phase. VoiceOver should announce the semantic state, not repeated animation details.

## Checkpoint

- The app appears in the menu bar.
- It does not appear in the Dock when `LSUIElement` is enabled.
- Debug controls demonstrate every state.
- Waiting takes priority over Running.
- Reduce Motion produces a static indicator.

## What you learned

You created a SwiftUI scene, injected shared observable state, rendered collections, called AppKit from SwiftUI, and built an accessible animation.

---

# Milestone 5 — Preferences and session persistence

## Goal

Save preferences with `UserDefaults` and recover safe session metadata from JSON.

## Preferences

Use `@AppStorage` for small values:

```swift
@AppStorage("indicator.blinkingEnabled") var blinkingEnabled = true
@AppStorage("notifications.enabled") var notificationsEnabled = false
@AppStorage("general.showIdleIcon") var showIdleIcon = true
```

Use reverse-DNS-style keys or another consistent namespace. Do not store sessions in `UserDefaults`.

## Application Support location

Use `FileManager`:

```swift
let baseURL = try fileManager.url(
    for: .applicationSupportDirectory,
    in: .userDomainMask,
    appropriateFor: nil,
    create: true
).appendingPathComponent("Agent Engine", isDirectory: true)
```

Create:

```text
~/Library/Application Support/Agent Engine/
├── sessions.json
├── events-pending/
└── Logs/
```

## Create SessionPersistence.swift

Give it an injected base directory so tests can use a temporary folder. Encode a versioned envelope rather than a bare array:

```swift
struct PersistedSessions: Codable {
    let schemaVersion: Int
    let sessions: [AgentSession]
}
```

Use `JSONEncoder` with ISO-8601 dates and `Data.write(options: .atomic)`. On load:

1. Return an empty list if the file does not exist.
2. Decode the envelope.
3. Reject unsupported future schema versions.
4. Convert expired Running sessions to Disconnected.
5. Report a diagnostic error without crashing the app.

Persist only safe session fields. Never persist event payloads, messages, transcripts, source code, tokens, environment variables, or command output.

## Checkpoint

- Blinking preference survives relaunch.
- Safe mock sessions survive relaunch.
- Corrupt JSON does not crash the app.
- Tests write only to a temporary directory.

## What you learned

You used `Codable`, file-system URLs, atomic writes, schema versions, and dependency injection for testable storage.

---

# Milestone 6 — Discover providers without changing anything

## Goal

Detect Codex, Claude, and known applications while keeping discovery read-only.

## Domain types

Create:

```swift
enum IntegrationStatus: String, Codable {
    case notFound
    case installed
    case connected
    case needsRepair
    case updateRequired
    case unsupported
}

struct ProviderInstallation: Identifiable {
    let id: ProviderID
    let executableURL: URL?
    let version: String?
    let configurationURL: URL?
    let status: IntegrationStatus
}
```

## Discovery order

For Codex and Claude, inspect:

1. `~/.local/bin`.
2. `/opt/homebrew/bin`.
3. `/usr/local/bin`.
4. Directories in the GUI process's `PATH`.
5. A previously selected custom path.

Use `FileManager.isExecutableFile(atPath:)`, resolve symlinks, and reject directories.

Do not automatically start a login shell. Shell startup files can print output, hang, or execute unrelated commands. If you later add “Scan shell PATH,” make it an explicit user action with a timeout.

Use `NSWorkspace.shared.urlForApplication(withBundleIdentifier:)` for known app bundle identifiers. Add a manual `NSOpenPanel` fallback.

## Version inspection

Use `Process` only for allowlisted provider candidates:

```text
codex --version
claude --version
```

Capture standard output and error through `Pipe`, limit retained output, and terminate after a short timeout. Never use `/bin/sh -c` to construct the command. Set `executableURL` and `arguments` directly.

## Integration settings UI

Show each provider as:

```text
Codex CLI
Installed · 0.x.y
/resolved/path/to/codex
[Connect] [Locate…]
```

Show detected editors separately as focus targets. Do not label Cursor or VS Code “connected” merely because their apps exist.

## Checkpoint

- Codex and Claude are detected even with a minimal GUI `PATH`.
- A missing executable produces `notFound`, not a crash.
- Duplicate/symlinked paths collapse to one installation.
- Discovery does not modify either provider's configuration.

## What you learned

You worked with `FileManager`, URLs, processes, timeouts, `NSWorkspace`, and the difference between discovery and integration.

---

# Milestone 7 — Build the helper and durable event inbox

## Goal

Deliver a normalized event from a command-line helper into the app before adding the Unix-socket fast path.

Starting with pending files creates a simpler end-to-end slice and later becomes the required fallback when the app is closed.

## Add a command-line target

In Xcode:

1. Choose **File → New → Target**.
2. Select **macOS → Command Line Tool**.
3. Name it `AgentEngineNotify`.
4. Choose Swift.
5. Add shared protocol files to both target memberships, or move them into a small local Swift package/shared framework target.

The helper must remain fast and silent. Claude hooks treat standard output as protocol output, so successful execution should write nothing to stdout.

## Helper command interface

Support:

```text
agent-engine-notify --provider codex <codex-json-argument>
agent-engine-notify --provider claude --event notification < JSON-on-stdin
agent-engine-notify --test --provider codex --project Demo
```

Parse fixed flags without invoking a shell. Return a nonzero exit code for invalid test invocations, but do not break normal provider operation just because Agent Engine is not running.

## Pending-file transport

If no socket is available:

1. Normalize only safe fields.
2. Encode one `AgentEvent` as JSON.
3. Write it to a unique temporary filename inside `events-pending`.
4. Atomically rename it to `<event-id>.json`.
5. Restrict the directory to the current user.

The app scans pending files at launch, validates each event, applies it, and then removes only the successfully processed file.

Set a maximum payload size of 64 KB before decoding.

## Bundle the helper

Add a Copy Files build phase to the app target so the release product contains:

```text
Agent Engine.app/Contents/Helpers/agent-engine-notify
```

Verify the helper exists in the built app rather than relying on a DerivedData path in provider configuration.

## Checkpoint

- A test helper invocation creates one pending event.
- Launching the app consumes it and changes the menu-bar state.
- Malformed and oversized files do not crash the app.
- The helper emits no prompt or response content.

## What you learned

You created multiple Xcode targets, shared types across products, read arguments/stdin, wrote atomic inbox files, and embedded a helper in an app bundle.

---

# Milestone 8 — Add the Unix domain socket fast path

## Goal

Deliver events while the app is running with low latency, while retaining the pending-file fallback.

## Choose a simple framing rule

Use one connection for one JSON event:

1. Helper connects.
2. Helper writes one JSON document.
3. Helper closes the write side.
4. App reads until EOF or 64 KB plus one byte.
5. App rejects oversized input.

This avoids inventing a streaming frame protocol in the MVP.

## Socket requirements

Use the Darwin POSIX socket APIs because the MVP avoids third-party networking dependencies. Isolate them behind small types:

```swift
protocol EventSending {
    func send(_ data: Data) throws
}

protocol EventReceiving: AnyObject {
    func start(onEvent: @escaping @Sendable (Data) -> Void) throws
    func stop()
}
```

Implementation requirements:

- Use a short socket filename such as `ae.sock`; Unix socket paths have a small platform limit.
- Create the parent directory with owner-only permissions.
- Before unlinking an old path, use `lstat` and verify it is a socket.
- Set socket permissions to owner read/write only.
- Accept connections on a background queue.
- Verify the peer belongs to the current user when possible.
- Bound every read.
- Decode and validate before calling `SessionStore` on `MainActor`.
- Remove the socket on clean shutdown.

If socket delivery fails, the helper writes the pending event instead. Event IDs make replay safe.

## Tests

Use a unique temporary directory and socket path for every test. Cover:

- Helper-to-receiver delivery.
- Two simultaneous helpers.
- Oversized input.
- Truncated JSON.
- Stale socket recreation.
- App-not-running fallback.
- Pending replay deduplication.

## Checkpoint

- A valid event updates the icon without opening the menu.
- Typical delivery is under 250 ms.
- Invalid clients cannot crash the app.
- Pending delivery still works when the app is closed.

## What you learned

You isolated low-level C APIs behind Swift protocols, moved blocking I/O off the main thread, and designed a reliable fast-path/fallback combination.

---

# Milestone 9 — Connect Codex CLI

## Goal

Normalize Codex completion notifications into Waiting sessions.

## Begin with fixtures

Capture a development payload from the installed Codex version, immediately redact it, and save only a synthetic fixture containing safe structural fields. Never commit prompts, assistant messages, source text, tokens, or real private paths.

Make decoding tolerant:

- Decode only fields Agent Engine uses.
- Make nonessential fields optional.
- Ignore unknown fields.
- Reject an absent session identifier or unsupported schema.

Codex's initial integration should map a completed turn to:

```text
attention_required + turn_completed → Waiting
```

Do not infer Approval or Running when the hook does not provide reliable evidence.

## Manual configuration first

Show a copyable user-level configuration entry for `~/.codex/config.toml`:

```toml
notify = [
  "/Applications/Agent Engine.app/Contents/Helpers/agent-engine-notify",
  "--provider",
  "codex"
]
```

The `[tui].notifications` setting controls terminal notifications and is not required for Agent Engine's external hook.

For the first release, detect and validate the `notify` entry but let the user edit TOML manually. Foundation does not include a TOML parser, and naïve string replacement may destroy comments or unrelated settings.

Only add one-click installation after choosing and testing a comment-preserving TOML solution. It must preview, back up, validate, atomically replace, and remove only Agent Engine's entry.

## Checkpoint

- Completing a Codex turn produces one Waiting session.
- The project name is derived from a safe `cwd` value when available.
- A repeated event does not create another session.
- Existing Codex configuration remains intact.

## What you learned

You built a tolerant adapter around an external payload and kept uncertain provider semantics out of the common state engine.

---

# Milestone 10 — Connect Claude Code

## Goal

Use Claude Code's richer hooks for Running, Waiting, Approval, Failure, and End states.

## Mapping

```text
SessionStart                         → session_started
UserPromptSubmit                     → work_started
Notification / idle_prompt           → attention_required
Notification / permission_prompt     → approval_required
StopFailure                          → failed
SessionEnd                            → session_ended
```

Do not also use `Stop` for ordinary waiting at first; it may duplicate `idle_prompt` notifications.

## Privacy boundary

Claude hook input can contain fields Agent Engine must not retain. Decode or extract only:

- `session_id`
- `cwd`
- `hook_event_name`
- `notification_type`

Ignore transcript paths, messages, prompts, assistant content, tool inputs, and tool outputs.

## Configuration service

The user-level file is:

```text
~/.claude/settings.json
```

Never point unit tests at this real path. Inject a temporary configuration URL.

For each selected hook, merge an Agent Engine command into the existing `hooks` object. Preserve all unrelated keys and hook entries. The command should quote the helper path correctly because the application name contains a space.

Connection workflow:

1. Read existing data, or start with an empty object if the file is absent.
2. Decode and verify the top-level JSON object.
3. Produce an in-memory updated object.
4. Show a redacted preview.
5. After confirmation, create a timestamped backup.
6. Write a temporary JSON file.
7. Decode the temporary file again.
8. Atomically replace the settings file.
9. Re-read and verify every owned hook entry.

On disconnect, remove only commands that exactly match Agent Engine's recorded installation. Never replace the current file with an old whole-file backup.

## Adapter tests

Use synthetic fixtures for:

- Idle prompt.
- Permission prompt.
- User prompt submission.
- Stop failure.
- Session end.
- Missing optional fields.
- Unknown hook event.
- Payload containing private fields that must not reach normalized JSON.

## Checkpoint

- Codex and Claude can be connected simultaneously.
- Claude permission requests display Approval.
- Disconnecting Claude leaves Codex unchanged.
- Existing Claude settings and unrelated hooks remain intact.
- Normalized and persisted data contains no transcript or message content.

## What you learned

You merged structured configuration safely, modeled provider capabilities, normalized events from stdin, and enforced privacy at the adapter boundary.

---

# Milestone 11 — Open the relevant application

## Goal

Let the user return to the terminal or project safely.

## Protocol

```swift
protocol SessionFocusHandler {
    func canFocus(_ session: AgentSession) -> Bool
    func focus(_ session: AgentSession) async throws
}
```

Start with two safe handlers:

1. Activate a known application bundle with `NSWorkspace`.
2. If no supported application is known, open the working-directory URL in Finder.

Never execute an incoming path as a command. Never accept an AppleScript or executable path from an event. Application handlers and bundle identifiers must come from an internal allowlist.

Precise terminal tab selection can come later because Apple Events may request Automation permission and behavior differs between terminals.

Opening an application may silence animation, but it must not permanently clear Waiting. The user could have focused a different terminal window. Only **Mark handled** or a reliable new-work event clears attention.

## Checkpoint

- Open activates a supported terminal/editor.
- Unknown terminal metadata falls back to Finder.
- Invalid directories fail visibly but safely.
- No shell command is constructed from event data.

---

# Milestone 12 — Native notifications and launch at login

## Notifications

Use `UNUserNotificationCenter`. Ask for authorization only after the user enables notifications in Settings; asking in context explains why the permission is needed.

Send at most one notification per unique attention event. Do not put prompts or response content into notification bodies. A safe message is:

```text
Claude Code needs attention in AgentEngine.
```

Test denied permission, sound disabled, quiet hours, and terminal-focused preferences.

## Launch at login

Use `SMAppService.mainApp`. Expose registration status in Settings and handle approval-required or denied states. Do not manually create a LaunchAgent for the main app.

## Checkpoint

- Permission is requested only after an explicit user action.
- One event creates at most one notification.
- Launch-at-login status matches System Settings.
- Disabling either feature takes effect immediately.

---

# Milestone 13 — Diagnostics, accessibility, and hardening

## Diagnostics screen

Show safe operational facts:

- App version.
- Socket status.
- Pending-event count.
- Provider installation and connection status.
- Provider executable version and safe path.
- Last safe event timestamp.
- Last error category.

Do not show raw hook payloads, transcript paths, environment variables, prompts, responses, tool input, or command output.

## Logging

Use `Logger` from `OSLog` for normal diagnostics. If you also maintain a local log file:

- Redact user names and private path components.
- Rotate by size and number of files.
- Never log raw provider payloads in Release.
- Make enhanced Debug logging an explicit development-only choice.

## Accessibility checklist

- Respect Reduce Motion.
- Make blinking optional.
- Use symbols and text, not only color.
- Give the menu-bar item a descriptive accessibility label.
- Verify keyboard navigation.
- Test increased contrast and light/dark appearance.

## Stale sessions

Run cleanup periodically and on launch:

- Expired Running becomes Disconnected.
- Old Idle sessions may be removed.
- Waiting and Approval should not silently disappear unless the user opted into expiration.

Use an injectable clock in tests so they do not sleep.

---

# Milestone 14 — Release preparation

Do this only after the local MVP is stable.

1. Test Debug and Release builds.
2. Test on a clean user account.
3. Archive through **Product → Archive**.
4. Add Developer ID signing.
5. Notarize the archive.
6. Test Gatekeeper on another supported Mac.
7. Test moving the app after integrations were configured.
8. Ensure the app can repair helper paths safely.
9. Test login, reboot, uninstall, and provider disconnect.
10. Write a privacy statement describing exactly what metadata is stored.

Do not begin notarization while state transitions or configuration removal are still unreliable.

---

# Recommended commit sequence

```text
chore: initialize macOS SwiftUI project
feat: add provider-neutral domain models
test: cover session transitions and aggregation
feat: add reactive session store
feat: add menu bar prototype and mock events
feat: persist preferences and safe session state
feat: discover local providers and focus targets
feat: add notification helper and pending inbox
feat: add unix socket event transport
feat: connect Codex notification events
feat: connect Claude Code hooks
feat: add session focus actions
feat: add native notifications and login item
feat: add diagnostics and stale session cleanup
```

Small commits let you compare, revert, and understand each architectural step.

# Debugging guide

## The app runs but no icon appears

- Confirm the AgentEngine scheme is running.
- Temporarily set `LSUIElement` to `NO`.
- Check whether the menu-bar extra was removed by the user.
- Look for runtime messages in the debug console.

## A new Swift file seems ignored

- Select the file.
- Open the File inspector.
- Confirm AgentEngine target membership.
- For helper-shared files, confirm the helper target too.

## SwiftUI does not refresh

- Confirm the store conforms to `ObservableObject`.
- Confirm changing properties use `@Published`.
- Confirm the view uses `@EnvironmentObject` or `@ObservedObject`.
- Confirm updates occur on `MainActor`.

## Tests accidentally touch real configuration

Stop immediately. Configuration and persistence services must receive their base URL through initializers. Tests should use a unique temporary directory and remove only that exact directory afterward.

## Hooks do not fire

Check each layer independently:

```text
provider config → helper launch → helper input → normalized event
               → socket/pending file → app receiver → session store
```

Use a synthetic test event first. Do not enable raw private-payload logging as a shortcut.

## Socket errors after a crash

Verify with `lstat` that the old path is a socket before unlinking it. Never delete an arbitrary file merely because it occupies the expected socket path.

# Definition of done for your learning build

Your MVP is ready when you can demonstrate all of the following:

- The app is a native menu-bar-only macOS application.
- Mock events demonstrate all states accessibly.
- State transitions and priority rules are unit tested.
- Codex and Claude are discovered independently.
- Either provider or both can be connected.
- Codex completion produces Waiting.
- Claude distinguishes Running, Waiting, Approval, Failure, and End where hooks provide those events.
- Multiple providers and sessions do not collide.
- Open uses an allowlisted application or Finder fallback.
- Mark handled stops attention immediately.
- Preferences and safe session metadata survive relaunch.
- Invalid and oversized events do not crash the app.
- Provider configuration changes are previewed, backed up, validated, and removable without overwriting unrelated changes.
- No prompts, responses, transcripts, source code, tokens, environment variables, or command output are stored.

# Official references

- Apple: [MenuBarExtra](https://developer.apple.com/documentation/swiftui/menubarextra)
- Apple: [SMAppService](https://developer.apple.com/documentation/servicemanagement/smappservice)
- Apple: [Asking permission for notifications](https://developer.apple.com/documentation/usernotifications/asking-permission-to-use-notifications)
- OpenAI: [Codex configuration reference](https://developers.openai.com/codex/config-reference)
- Anthropic: [Claude Code hooks guide](https://code.claude.com/docs/en/hooks-guide)
- Anthropic: [Claude Code hooks reference](https://code.claude.com/docs/en/hooks)

Treat provider documentation as versioned external behavior. Re-check it before implementing or changing an adapter, and keep redacted fixtures for the exact CLI versions you test.
