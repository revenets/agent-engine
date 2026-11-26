# Agent Engine — Implementation and Environment Setup Plan

> **Design revision (2026-11-26):** The floating traffic-light Stoplight is replaced by a floating **agent list widget** (section 3.1). A single aggregate light could not show which of several concurrent agents needs attention. The widget is a rounded rectangle listing every active agent session with its project, provider, and textual status; sessions that need user action show a blinking dot; clicking a row focuses the terminal running that agent. The menu-bar item remains a stable launcher/status control and must not rely on color or animation. Sections that mention a blinking menu-bar icon or a Stoplight are historical.

## 1. Product goal

Agent Engine is a small native macOS menu-bar application that displays a check-engine indicator whenever a local AI coding agent needs the user's attention.

The first release targets both Codex CLI and Claude Code. The user may connect either provider or both. Cursor, VS Code, Terminal, and iTerm2 are initially detected as applications that Agent Engine can focus; they are not considered event providers until a supported event integration exists.

Provider discovery, provider connection, and session monitoring are separate concepts:

- **Discovered:** an executable, application, or configuration was found.
- **Installed:** a supported provider executable was validated.
- **Connected:** Agent Engine's hook is present and valid in that provider's configuration.
- **Needs repair:** the provider is installed, but its Agent Engine hook is missing or invalid.
- **Unsupported:** an application was detected, but no event adapter is available.

### Primary workflow

1. The user starts Codex CLI or Claude Code in a project.
2. Agent Engine shows that an agent is working.
3. The user switches to another application.
4. Codex completes a turn, asks a question, requests approval, or fails.
5. The floating agent list in the top-right corner shows a blinking dot next to that session.
6. The user clicks the row to jump to the terminal running that agent.
7. The dot stops blinking; the session returns to Working when the agent resumes, or the user marks it handled from the menu.

## 2. MVP scope

### Included

- Native macOS menu-bar application
- Automatic discovery of supported provider CLIs and known terminal/editor applications
- An onboarding screen where Codex CLI and Claude Code can be connected independently
- Codex CLI notification integration
- Claude Code hooks integration
- Multiple concurrent agent sessions
- Idle, working, waiting, approval, failed, and disconnected states
- A stable monochrome menu-bar icon (no animation or color dependency)
- A floating agent list widget showing every active session and its status
- A blinking dot on each session that needs user action, until the user opens it
- Session list containing project, provider, state, and waiting duration
- Open terminal/application action
- Mark-as-handled action
- Optional macOS notification and sound
- Launch at login
- Persistent preferences and recoverable session state
- Local diagnostic log with no prompts or source content
- Stale-session cleanup
- Configuration preview, backup, validation, and provider-specific disconnect

### Excluded from the first release

- Responding to an agent from the menu bar
- Reading or storing prompts and responses
- Full Codex Desktop observation
- Cursor or VS Code agent-event integration; they are focus targets only
- Full Claude Desktop observation
- Browser extension
- Mobile or remote notifications
- Cloud accounts or synchronization
- App Store distribution

## 3. State and interface design

| Session state | Widget row | Meaning |
| --- | --- | --- |
| Idle | "Idle", no dot | Session known, nothing happening |
| Running | "Working", no dot | The agent is working |
| Completed | "Done", steady green dot | The agent finished its turn (`Stop` hook); nothing is blocked |
| Waiting | "Waiting for you", blinking orange dot | The agent asked a question and is blocked on the answer |
| Approval | "Needs approval", blinking orange dot | The agent is blocked on a permission prompt |
| Failed | "Failed", blinking red dot | The agent stopped with an error |
| Disconnected | "Disconnected", no dot | No events for longer than the expiration period |

Ended sessions are removed from the widget and menu. The menu-bar icon is a stable monochrome symbol in every state.

Global state priority:

```text
Approval > Waiting > Failed > Running > Idle
```

If one session is running and another is waiting, the menu-bar indicator must show `Waiting`.

### 3.1 Floating agent list widget

Implement the widget as a borderless, non-activating, always-on-top `NSPanel` (`SessionWidgetController`) hosting a SwiftUI `SessionWidgetView`. It is pinned to the top-right of the visible frame, re-pinned when its height changes or screens change, and uses `level = .floating`. It never becomes key or steals focus when status changes. The panel observes `SessionStore` directly, not through the menu-bar label.

Layout: one rounded rectangle (material background) with one row per session, in creation order so rows do not jump when states change. Each row shows the provider icon (template image so it adapts to light/dark), the project name, and `Provider · Status` text.

Attention: sessions whose state is `waiting`, `approvalRequired`, or `failed` (`AgentSession.needsAction`) show a dot at the trailing edge — orange for waiting/approval, red for failed. The dot blinks until the user opens that session, then stays steady until the session's next event (`AgentSession.isAcknowledged`, reset by the reducer on every event). With Reduce Motion the dot is steady. Color is never the only signal; the status text always says what is needed.

Navigation: clicking a row calls `SessionFocusService`, which activates the terminal/editor from the event's `terminal.application` bundle ID when it is in the internal allowlist (Terminal, iTerm2, VS Code, Cursor, Warp, Ghostty), and otherwise opens the working directory. Selecting the exact tab or window by TTY is a later step that needs Automation permission (section 13).

The panel is hidden when there are no sessions or when the user turns it off in Settings (`widget.visible`). The menu-bar item remains available as the fallback.

Suggested menu content:

```text
Agent Engine

⚠ Creatext
  Waiting for response · 2m
  [Open Codex] [Mark handled]

● Budgeterian
  Working · 18s

────────────────────
Pause notifications
Launch at login
Settings…
Quit
```

## 4. Environment setup

### 4.1 Hardware and operating system

Minimum development environment:

- An Apple Silicon or Intel Mac
- macOS 14 or newer
- Approximately 5–10 GB of free disk space for Xcode and build artifacts
- Internet access for Xcode installation, Codex installation, and optional package downloads

Target macOS 14 initially. This keeps the implementation simple and provides modern SwiftUI menu-bar APIs. The deployment target can be lowered later if testing shows a meaningful need.

### 4.2 Required software

Install:

1. Xcode from the Mac App Store or Apple Developer downloads.
2. Xcode Command Line Tools.
3. Git.
4. Codex CLI for the real integration tests.

Homebrew is helpful but not required.

Verify or install the command-line tools:

```bash
xcode-select --install
```

After installing Xcode, open it once, accept its license, and allow it to install additional components. Then select the active developer directory if necessary:

```bash
sudo xcode-select --switch /Applications/Xcode.app/Contents/Developer
```

Verify the installation:

```bash
xcodebuild -version
swift --version
git --version
```

Optional Homebrew installation check:

```bash
brew --version
```

Install Codex CLI using one of its supported installation methods. For example:

```bash
brew install --cask codex
```

or:

```bash
npm install -g @openai/codex
```

Verify Codex:

```bash
codex --version
```

Then launch it once and complete authentication:

```bash
codex
```

### 4.3 Accounts

For local development and unsigned personal builds:

- An Apple Developer membership is not required.
- A normal Apple ID can be used for basic local signing if Xcode requests a development team.

For distribution to other Macs:

- Apple Developer Program membership
- Developer ID Application certificate
- Notarization credentials

Signing and notarization should be postponed until the local MVP works.

### 4.4 Repository setup

Create a repository folder:

```bash
mkdir AgentEngine
cd AgentEngine
git init
```

Create an appropriate `.gitignore` before the first commit. It should exclude at least:

```gitignore
.DS_Store
DerivedData/
build/
*.xcuserstate
xcuserdata/
.swiftpm/
.build/
```

Create the Xcode project inside this repository rather than creating a second nested `AgentEngine/AgentEngine` repository.

### 4.5 Xcode project creation

In Xcode:

1. Select **File → New → Project**.
2. Choose **macOS → App**.
3. Product name: `AgentEngine`.
4. Interface: `SwiftUI`.
5. Language: `Swift`.
6. Testing system: Swift Testing or XCTest.
7. Leave Core Data and CloudKit disabled.
8. Set the deployment target to macOS 14.0.
9. Choose a reverse-DNS bundle identifier, such as `com.yourname.AgentEngine`.

Do not add third-party dependencies initially. Foundation, SwiftUI, AppKit, ServiceManagement, and UserNotifications cover the proposed MVP.

### 4.6 Menu-bar-only configuration

Use `MenuBarExtra` as the primary scene. Set the application as an agent UI application so it does not appear in the Dock.

Add this key to the application target's Info settings:

```xml
<key>LSUIElement</key>
<true/>
```

During early development, it can be useful to keep a regular settings window or temporarily allow a Dock icon for debugging. The final behavior should be menu-bar-only.

### 4.7 Capabilities and permissions

Initial prototype:

- App Sandbox may remain disabled while validating the Unix socket, terminal discovery, and configuration workflow.
- No Accessibility or Automation permission should be requested for the first prototype.

Before public distribution, explicitly decide whether to sandbox the app. Precise control of Terminal or iTerm tabs may require Automation permission and can complicate sandboxing. The basic “open terminal application” action can be implemented first without precise tab control.

Optional capabilities added later:

- User Notifications
- Launch at Login through `SMAppService`
- Automation permission for terminal-specific focusing

Avoid Accessibility permission unless no safer integration can provide the required behavior.

### 4.8 Development configuration

Use Xcode build configurations rather than secrets committed to the repository:

- `Debug`: verbose local logs and test-event menu
- `Release`: reduced logs and production settings

No API key is required because the app observes local Codex events and does not call the OpenAI API itself.

No Anthropic API key is required either. Agent Engine observes local Claude Code hooks and must never inspect authentication files.

Recommended local paths:

```text
~/Library/Application Support/Agent Engine/
├── agent-engine.sock
├── sessions.json
├── events-pending/
└── Logs/
    └── agent-engine.log
```

Do not use temporary system folders for durable state. The socket may be recreated on every launch, while session state and pending events belong in Application Support.

### 4.9 First environment verification

Before implementing Codex integration, confirm that a minimal menu-bar application can:

1. Build without errors.
2. Display a menu-bar icon.
3. Open and close its menu.
4. Switch between mock idle, running, and waiting states.
5. Continue running without a Dock icon.
6. Persist a test preference using `UserDefaults`.

Commit this baseline separately:

```bash
git add .
git commit -m "chore: initialize macOS menu bar app"
```

## 5. Recommended technology

- Swift and SwiftUI
- `MenuBarExtra` for menu-bar UI
- Observation or `ObservableObject` for reactive state
- Foundation networking and file APIs
- Unix domain socket for local event delivery
- JSON with `Codable` for the event protocol
- `UserDefaults` or `@AppStorage` for settings
- Codable JSON file for recoverable session state
- `NSWorkspace` for opening applications and directories
- `SMAppService` for launch at login
- `UserNotifications` for optional notification banners
- Swift Testing or XCTest

Electron and React Native macOS are not recommended for this utility. They would increase binary size, memory usage, packaging complexity, and background overhead without providing an advantage for this small native interface.

## 6. High-level architecture

```text
ProviderDiscoveryService
    ├── Codex CLI
    ├── Claude Code
    └── terminal/editor applications
    ↓
IntegrationManager
    ├── CodexAdapter
    └── ClaudeAdapter
    ↓ provider hook payload
Agent Engine shared bridge executable
    ↓ provider-neutral JSON over Unix socket
EventReceiver
    ↓
SessionStore
    ↓
StateAggregator
    ├── Menu-bar indicator
    ├── Session menu
    └── macOS notifications
```

Primary modules:

1. `ProviderDiscoveryService`: finds known executables, configurations, and application bundles without scanning the whole disk.
2. `IntegrationManager`: owns provider connection status and coordinates preview/install/remove operations.
3. `EventReceiver`: receives and validates local events.
4. `SessionStore`: owns current session state and persistence.
5. `StateAggregator`: calculates the global indicator state.
6. `IndicatorController`: controls icon, badge, and animation.
7. `NotificationService`: sends optional native notifications.
8. `SessionFocusService`: opens the appropriate application.
9. `AgentIntegration`: describes discovery, capabilities, configuration, and normalization for one provider.
10. `CodexAdapter` and `ClaudeAdapter`: implement the initial provider integrations.

### 6.1 Provider discovery

A GUI application may not inherit the same `PATH` as the user's interactive shell. Discovery must therefore combine:

1. Known safe locations such as `~/.local/bin`, `/opt/homebrew/bin`, and `/usr/local/bin`.
2. Executable names found in the app process's `PATH`.
3. Known application bundle identifiers through `NSWorkspace`.
4. Presence of provider configuration files, used only as supporting evidence.
5. A manual **Locate…** action using `NSOpenPanel`.

Do not recursively search the user's disk. Resolve symbolic links, verify that candidates are regular executable files, and only invoke built-in, allowlisted provider candidates with `--version`. Apply a timeout and output-size limit to version checks.

Discovery status:

```swift
enum IntegrationStatus: String, Codable {
    case notFound
    case installed
    case connected
    case needsRepair
    case updateRequired
    case unsupported
}
```

Installation detection does not prove authentication, and configuration-file presence does not prove that an executable is installed.

### 6.2 Provider capabilities

Providers do not emit identical lifecycle events. Each adapter must advertise its capabilities so the UI never promises a state it cannot observe:

```swift
struct ProviderCapabilities: OptionSet, Codable {
    let rawValue: Int

    static let workStarted      = Self(rawValue: 1 << 0)
    static let waiting          = Self(rawValue: 1 << 1)
    static let approvalRequired = Self(rawValue: 1 << 2)
    static let failure          = Self(rawValue: 1 << 3)
    static let sessionEnded     = Self(rawValue: 1 << 4)
    static let projectDirectory = Self(rawValue: 1 << 5)
}
```

Codex's initial notification hook reliably supplies attention after a completed turn but should not claim exact work-start, response, or approval detection. Claude Code hooks can distinguish user prompt submission, idle waiting, permission prompts, failures, and session end.

## 7. Suggested project structure

```text
AgentEngine/
├── AgentEngine.xcodeproj
├── AgentEngine/
│   ├── App/
│   │   ├── AgentEngineApp.swift
│   │   └── AppDelegate.swift
│   ├── Domain/
│   │   ├── AgentEvent.swift
│   │   ├── ProviderID.swift
│   │   ├── AgentSession.swift
│   │   └── AgentState.swift
│   ├── Services/
│   │   ├── ProviderDiscoveryService.swift
│   │   ├── IntegrationManager.swift
│   │   ├── IntegrationConfigurationStore.swift
│   │   ├── ExecutableInspector.swift
│   │   ├── EventReceiver.swift
│   │   ├── SessionStore.swift
│   │   ├── StateAggregator.swift
│   │   ├── NotificationService.swift
│   │   ├── LaunchAtLoginService.swift
│   │   └── SessionFocusService.swift
│   ├── Integrations/
│   │   ├── AgentIntegration.swift
│   │   ├── ProviderCapabilities.swift
│   │   ├── Codex/
│   │       ├── CodexAdapter.swift
│   │       ├── CodexDiscovery.swift
│   │       ├── CodexConfigService.swift
│   │       └── CodexPayload.swift
│   │   └── Claude/
│   │       ├── ClaudeAdapter.swift
│   │       ├── ClaudeDiscovery.swift
│   │       ├── ClaudeConfigService.swift
│   │       └── ClaudePayload.swift
│   ├── UI/
│   │   ├── MenuBar/
│   │   ├── Sessions/
│   │   └── Settings/
│   └── Resources/
│       └── Assets.xcassets
├── AgentEngineNotify/
│   └── main.swift
├── AgentEngineTests/
│   ├── StateAggregatorTests.swift
│   ├── SessionStoreTests.swift
│   ├── CodexAdapterTests.swift
│   └── ClaudeAdapterTests.swift
├── docs/
└── README.md
```

The bridge can be a second executable target inside the same Xcode project. The application bundle can ship it under `Contents/Helpers/agent-engine-notify`.

## 8. Normalized event protocol

Use a provider-neutral, versioned JSON protocol:

```json
{
  "schemaVersion": 1,
  "eventId": "23C878F2-60C2-4411-A7DC-3EC1FB663184",
  "provider": "codex",
  "event": "attention_required",
  "reason": "turn_completed",
  "sessionId": "codex-98b31",
  "projectName": "Creatext",
  "workingDirectory": "/Users/user/projects/creatext",
  "terminal": {
    "application": "com.googlecode.iterm2",
    "tty": "/dev/ttys004"
  },
  "timestamp": "2026-09-03T10:30:00Z"
}
```

The bridge accepts provider input in two ways:

- Codex supplies its JSON notification payload as a command argument.
- Claude Code supplies hook JSON on standard input.

Provider payloads must be normalized inside the bridge or adapter boundary. Raw prompt text, assistant output, notification messages, transcript paths, authentication data, and command output must be discarded rather than forwarded or persisted.

Initial event types:

```swift
enum AgentEventType: String, Codable {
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
```

Attention reasons:

```swift
enum AttentionReason: String, Codable {
    case question
    case approval
    case turnCompleted = "turn_completed"
    case taskCompleted = "task_completed"
    case error
    case unknown
}
```

## 9. Session model and transitions

```swift
struct SessionKey: Hashable, Codable {
    let providerID: String
    let externalSessionID: String
}

struct AgentSession: Identifiable, Codable {
    let id: SessionKey
    let provider: AgentProvider
    var projectName: String
    var workingDirectory: String?
    var state: AgentSessionState
    var attentionReason: AttentionReason?
    var terminalContext: TerminalContext?
    var createdAt: Date
    var updatedAt: Date
    var waitingSince: Date?
    var lastEventId: String?
}
```

Use the compound key everywhere in dictionaries and persistence. Session identifiers are provider-owned and are not guaranteed to be globally unique.

```swift
enum AgentSessionState: String, Codable {
    case idle
    case running
    case waiting
    case approvalRequired = "approval_required"
    case failed
    case disconnected
}
```

Core transition table:

| Current state | Event | New state |
| --- | --- | --- |
| None/Idle | `work_started` | Running |
| Running | `turn_completed` | Waiting |
| Running | `attention_required` | Waiting |
| Running | `approval_required` | Approval |
| Waiting/Approval | `work_started` | Running |
| Any | `failed` | Failed |
| Any | `session_ended` | Idle |
| Waiting/Approval | `handled` | Idle or Running |

Use `eventId` for deduplication. Reject state-changing events older than the latest accepted state transition for the same session.

## 10. Provider integration plan

### 10.1 Shared integration contract

```swift
protocol AgentIntegration {
    var descriptor: ProviderDescriptor { get }

    func detectInstallation() async -> ProviderInstallation
    func inspectConnection() async -> IntegrationStatus
    func makeConnectionPlan() async throws -> ConfigurationChange
    func connect(using change: ConfigurationChange) async throws
    func disconnect() async throws
    func normalize(_ payload: Data) throws -> [AgentEvent]
}
```

Configuration planning must be separate from configuration mutation. This allows the UI to show a review screen and makes adapters testable with fixture files.

### 10.2 Codex CLI

#### Level 1: Codex notification command

Configure the user-level Codex file at `~/.codex/config.toml` to invoke the bridge:

```toml
notify = [
  "/Applications/Agent Engine.app/Contents/Helpers/agent-engine-notify"
]

[tui]
notifications = true
notification_condition = "always"
```

The top-level `notify` command is the Agent Engine integration. The `[tui]` notification settings control terminal notifications and are optional; they must not be presented as required for connecting Agent Engine.

During development, use the helper path in Xcode's built product or install a stable development copy in a known local directory. Do not hardcode a DerivedData path into permanent Codex configuration.

Codex configuration is TOML. Foundation has no TOML parser, so the first release should provide a copyable manual setup and validate it. One-click editing must wait until the project adopts a tested, comment-preserving TOML library or implements an equally safe structural editor.

Any later configuration installer must:

1. Locate the current user-level Codex configuration.
2. Read and parse existing TOML without discarding comments or unrelated settings.
3. Show the proposed change.
4. Back up the original configuration.
5. Apply only after confirmation.
6. Offer uninstall/restore behavior.

Disconnect must remove only the exact Agent Engine entry. It must not restore an entire old backup over unrelated edits made since connection.

The bridge should capture or derive:

- Codex notification payload
- Current working directory, when available
- Parent process and terminal bundle identifier
- TTY, when available
- Receipt timestamp
- Provider identifier

All completed turns can initially map to `attention_required`. Even when Codex cannot distinguish a question from successful completion, both mean that the user should look at the agent.

### 10.3 Claude Code

Claude Code hooks live in `~/.claude/settings.json` for user-level setup. Hook commands receive JSON on standard input. Install only the hooks needed for state observation:

| Claude hook | Normalized state/event |
| --- | --- |
| `SessionStart` | Session discovered |
| `UserPromptSubmit` | `work_started` |
| `Notification` with `idle_prompt` | `attention_required` / Waiting |
| `Notification` with `permission_prompt` | `approval_required` |
| `StopFailure` | `failed` |
| `SessionEnd` | `session_ended` |

Prefer `Notification: idle_prompt` over also using `Stop` for the same waiting transition; registering both can cause duplicate attention events. If later evidence shows that `Stop` is needed as a fallback, add provider-specific correlation or a short deduplication window.

The Claude adapter may inspect `session_id`, `cwd`, `hook_event_name`, and `notification_type`. It must ignore `transcript_path`, `message`, prompt content, assistant content, and tool details.

When editing JSON configuration:

1. Preserve all unrelated keys and existing hook entries.
2. Add a uniquely recognizable Agent Engine command to the relevant hook arrays.
3. Write a backup and a temporary file.
4. Decode the temporary file before atomically replacing the original.
5. On disconnect, remove only entries exactly owned by Agent Engine.

### 10.4 Connection transaction

Every provider connection follows the same user-visible sequence:

```text
Discover → Inspect → Preview change → Confirm → Back up
         → Write temporary file → Validate → Atomic replace → Verify
```

Record the provider ID, helper path, configuration path, connection timestamp, and a fingerprint of the exact installed entry. Never record the entire user configuration.

### 10.5 Optional Codex launcher wrapper

Add an optional `agent-codex` command that wraps `codex` and emits:

- `session_started`
- `work_started`
- `session_ended`
- Failure events

It must preserve arguments, environment, exit code, Unix signals, standard input/output, terminal resizing, and interactive TTY behavior. Keep it optional until pseudo-terminal behavior is thoroughly tested.

### 10.6 Codex App Server

For a later high-reliability mode, integrate with structured turn and approval events from Codex App Server. This provides exact `turn/started`, `turn/completed`, and approval transitions, but the app would need to launch and manage the Codex process instead of merely observing an existing official client.

## 11. Detecting when the user responds

This is the central MVP limitation.

Implement in stages:

1. **Explicit acknowledgment:** `Open Codex` and `Mark handled` stop blinking.
2. **Application focus heuristic:** opening the relevant terminal silences animation but keeps the session listed as waiting.
3. **Wrapper activity:** new Codex work sends `work_started` and changes `Waiting → Running`.
4. **App Server:** structured new-turn events provide the long-term reliable transition.

Do not clear the session permanently merely because Terminal became active; the user may have opened a different window.

## 12. Indicator implementation

### 12.1 Stable menu-bar control

Use one monochrome template image (or an SF Symbol) suitable for both light and dark menu bars. The menu-bar label is intentionally static: it opens the menu and provides a reliable fallback when the floating widget is hidden. Do not animate it, tint it, or use it as the source of truth for the colored status.

### 12.2 Attention dot animation

The only animation in the app is the per-row attention dot in the floating agent list (section 3.1):

- The dot fades between full and 20% opacity every 650 ms, with a 300 ms ease, while the session needs action and has not been acknowledged.
- Opening the session (clicking the row or **Open** in the menu) acknowledges it: the dot stays visible but stops blinking.
- Any new event for the session clears the acknowledgment, so a new question or failure blinks again.
- Rows that are working, idle, or disconnected have no dot and no animation.

The blink loop lives in the row's dot view and is cancelled automatically when the row disappears or stops needing action.

Accessibility requirements:

- Respect Reduce Motion: show a steady dot.
- Do not communicate state through color alone: every row includes status text and an accessibility label.
- Allow the widget to be hidden; never remove the menu fallback.
- Provide descriptive text inside the menu.

Use an original generic engine-warning vector rather than tracing a manufacturer-specific dashboard symbol.

## 13. Opening the relevant session

MVP behavior:

- Open or activate the detected terminal application.
- If terminal detection is unavailable, open the project's directory in Finder.

Later record:

- Terminal bundle identifier
- TTY
- Working directory
- Window title
- Process ID
- Codex thread/session identifier, if available

Implement focus behavior behind a protocol:

```swift
protocol SessionFocusHandler {
    func canFocus(_ session: AgentSession) -> Bool
    func focus(_ session: AgentSession) async throws
}
```

Potential handlers include Terminal, iTerm2, VS Code, Cursor, and Codex Desktop. Precise tab selection through AppleScript must remain optional because it can trigger Automation permission requests.

## 14. Settings

### General

- Launch at login
- Show icon while idle
- Automatically clear handled sessions
- Running-session expiration period
- Start as menu-bar-only

### Indicator

- Enable blinking
- Blink speed
- Show waiting count
- Show running state
- Respect Reduce Motion

### Notifications

- Native notification on attention event
- Notification sound
- Notify only while terminal is unfocused
- Optional reminder interval
- Quiet hours

### Integrations

For each provider show:

- Installed/not installed
- Executable path and detected version
- Connected/disconnected
- Supported event capabilities
- Last received event
- Setup status
- Preview configuration action
- Install configuration action
- Send test event action
- Remove integration action
- Locate executable action

The user may connect Codex, Claude, or both. Connecting or disconnecting one provider must not change another provider's configuration or sessions.

## 15. Persistence

Use `UserDefaults` or `@AppStorage` for preferences. Persist recoverable session state as Codable JSON in Application Support.

Persist only:

- Session ID
- Provider
- Project name and directory
- State
- Timestamps
- Safe application focus metadata

Never store:

- Prompts
- Agent responses
- Source code
- Command output
- Authentication tokens
- Environment variables

## 16. Security requirements

The local event receiver must:

- Create its Unix socket inside the user's private Application Support directory.
- Restrict permissions to the current user.
- Reject messages larger than a fixed limit such as 64 KB.
- Validate schema version and every required field.
- Treat paths, project names, and bundle identifiers as untrusted input.
- Never execute an incoming field as a shell command.
- Ignore arbitrary AppleScript or executable paths supplied in events.
- Use an internal allowlist of supported application focus handlers.
- Authenticate local socket peers as the current user where the platform API permits it.

Provider discovery and configuration must:

- Never execute a path supplied by an incoming event.
- Run version checks only for built-in provider definitions or a path explicitly selected by the user.
- Apply a timeout and an output limit to child processes.
- Never source a user's shell startup files during automatic launch-time discovery.
- Never follow configuration paths obtained from hook payloads.
- Never read Claude transcript files or Codex session histories.

Logs should redact usernames, prompt-like content, tokens, environment variables, and command output. Add log rotation so diagnostics cannot grow indefinitely.

## 17. Implementation phases

### Phase 0 — Provider feasibility spike

Deliverables:

- Read-only discovery prototype for Codex CLI and Claude Code
- Detection of Terminal, iTerm2, Cursor, and VS Code as focus targets
- Captured, redacted payload fixtures from Codex `notify` and selected Claude hooks
- Provider capability matrix
- Written decision for manual versus automated configuration per provider

Acceptance criteria:

- Discovery works when the GUI app has a minimal `PATH`
- No recursive disk scan is used
- No prompt, response, transcript, token, or source content enters fixtures
- Missing or unknown providers do not prevent the app from launching

Estimated effort: 1–2 days.

### Phase 1 — UX prototype

Deliverables:

- Menu-bar-only SwiftUI application
- Mock idle, running, waiting, approval, and failure states
- Floating agent list widget with per-session attention dots
- Session menu
- Basic settings window
- Light/dark appearance verification

Acceptance criteria:

- No Dock icon in normal mode
- Clear but non-distracting waiting animation
- Multiple mock sessions are readable
- Reduce Motion produces a static alternative

Estimated effort: 1–2 days.

### Phase 2 — State engine

Deliverables:

- Domain models
- Session store
- Pure transition reducer
- Global state aggregation
- Persistence
- Stale-session rules
- Unit tests

Acceptance criteria:

- Deterministic state transitions
- Duplicate-event protection
- Waiting priority over running
- Meaningful state restoration after relaunch
- Expired running sessions become disconnected

Estimated effort: 1–2 days.

### Phase 3 — Local event bridge

Deliverables:

- Unix socket receiver
- Helper executable
- JSON validation
- Pending-event fallback when the app is closed
- Test-event command
- Command-argument input for Codex and standard-input JSON for Claude Code

Suggested test interface:

```bash
agent-engine-notify \
  --event attention_required \
  --provider codex \
  --project Creatext
```

Acceptance criteria:

- Valid event changes the icon in under 250 ms
- App does not need its menu open
- Invalid messages cannot crash the app
- Only the current user can write to the socket

Estimated effort: 2–3 days.

### Phase 4 — Provider discovery and onboarding

Deliverables:

- Provider discovery service
- Integration status and capability UI
- Independent Codex and Claude connection toggles
- Manual executable selection
- Configuration preview and ownership records

Acceptance criteria:

- Installed, connected, needs-repair, and unsupported states are distinct
- Both providers can be enabled simultaneously
- Disabling one provider does not affect the other
- Version checks time out safely

Estimated effort: 2–3 days.

### Phase 5 — Codex CLI adapter

Deliverables:

- Raw payload logging in development mode
- Payload normalization
- Safe configuration installer
- Backup and rollback
- Diagnostics screen
- Setup documentation

Acceptance criteria:

- Completing a Codex turn triggers attention
- Project metadata is captured where available
- Repeated events do not create duplicate sessions
- Existing Codex configuration remains intact

Estimated effort: 2–4 days.

For the first usable build, replace the automatic TOML installer with manual instructions plus semantic connection validation. Treat the automatic installer as incomplete until comment-preserving edits and removal behavior are tested.

### Phase 6 — Claude Code adapter

Deliverables:

- Claude payload models and fixtures
- Hook normalization for start, work, idle, approval, failure, and end
- Safe JSON configuration merge
- Preview, backup, validation, and exact-entry removal
- Diagnostics and test-hook action

Acceptance criteria:

- `UserPromptSubmit` changes the session to Running
- `idle_prompt` changes it to Waiting
- `permission_prompt` changes it to Approval
- Existing settings and hooks remain intact
- Transcript and message content are discarded

Estimated effort: 2–4 days.

### Phase 7 — Attention workflow

Deliverables:

- Mark handled
- Open terminal/application
- Focus-based animation silencing
- Native notifications and optional sound
- Waiting duration

Acceptance criteria:

- `Open` activates the intended application or safe fallback
- Opening a session stops its dot blinking immediately; `Mark handled` clears the attention state
- One native notification per unique event
- Quiet hours and preferences are respected

Estimated effort: 2–3 days.

### Phase 8 — Optional Codex wrapper

Deliverables:

- `agent-codex` launcher
- Start, stop, and failure events
- Argument, signal, and exit-code forwarding
- Installation instructions
- Terminal compatibility tests

Acceptance criteria:

- Codex remains fully interactive
- `Ctrl+C` and terminal resize work
- Exit status remains unchanged
- Starting work clears the waiting state
- Closing Codex ends or disconnects the session

Estimated effort: 3–6 days.

### Phase 9 — Packaging and distribution

Deliverables:

- Release archive
- Signed and notarized app for external distribution
- DMG or ZIP package
- Launch-at-login support
- Update strategy
- Privacy description

Acceptance criteria:

- Runs on a clean supported Mac without Xcode
- Passes Gatekeeper
- Survives reboot and login
- Uninstalls cleanly
- Removes or restores Codex configuration safely

Estimated effort: 2–4 days.

## 18. Testing strategy

### Unit tests

Cover:

- Every state transition
- Global priority calculation
- Duplicate IDs
- Out-of-order timestamps
- Unknown provider and event values
- Missing optional fields
- Session expiration
- Multiple concurrent sessions
- Persistence migration between schema versions
- Compound provider/session identifiers
- Provider capability reporting
- Discovery with missing, duplicate, symlinked, and non-executable candidates
- Configuration preview and exact-entry removal
- Child-process timeout and output limits

Examples:

```text
running + turnCompleted = waiting
waiting + workStarted = running
approval + handled = idle
failed + workStarted = running
```

### Integration tests

Cover:

- Helper-to-socket delivery
- App closed when event arrives
- Pending event replay after launch
- Socket recreation after crash
- Existing Codex configuration with and without a `notify` entry
- Existing Claude configuration with unrelated hooks and settings
- Codex argument payload and Claude standard-input payload
- Connecting both providers and disconnecting each independently
- Working directories containing spaces and Unicode characters
- Multiple simultaneous Codex processes
- Large and malformed payload rejection

### Manual system matrix

Test:

- Terminal.app
- iTerm2
- VS Code integrated terminal
- Cursor integrated terminal
- Light and dark appearance
- Reduce Motion
- Multiple monitors
- Hidden menu-bar items
- Focus mode and notifications disabled
- Reboot/login
- Codex upgrade
- App moved to a different directory

## 19. Major risks

| Risk | Impact | Mitigation |
| --- | --- | --- |
| Codex completion does not specifically mean “waiting” | Medium | Treat all completed turns as attention-required |
| No reliable event when the user responds | High | Manual handling first; wrapper or App Server later |
| Provider payload changes | Medium | Versioned, tolerant adapters and payload fixtures |
| Codex Desktop does not invoke CLI hooks | High | Explicitly scope MVP to Codex CLI |
| Precise terminal focusing is inconsistent | Medium | Activate the app first and make tab focusing optional |
| Wrapper disrupts interactive TTY behavior | High | Keep it optional and test PTY behavior thoroughly |
| Blinking becomes distracting | Medium | Settings, focus silencing, and Reduce Motion support |
| Stale sessions remain green | Medium | Heartbeat or configurable expiration |
| Installer damages existing TOML | High | Preview, structural edit, backup, rollback, and tests |
| GUI app cannot see the user's shell `PATH` | High | Known paths, inherited PATH, bundle discovery, and manual Locate action |
| Multiple providers reuse a session ID | Medium | Compound `providerID + externalSessionID` session key |
| Provider emits overlapping completion events | Medium | Provider-specific event selection, IDs, and correlation window |
| Hook payload exposes private content | High | Allowlist safe fields and discard content at the adapter boundary |
| Updating a provider config removes user changes | High | Exact-entry ownership and removal; never restore a whole stale backup |

## 20. Release roadmap

### Version 0.1

- Mock states
- Menu-bar indicator
- Manual test controls
- Read-only provider discovery

### Version 0.2

- Local event receiver
- Generic notification CLI
- Multiple sessions

### Version 0.3

- Codex `notify` integration
- Claude Code hooks integration
- Project detection
- Native notifications

### Version 0.4

- Open relevant terminal
- Launch at login
- Configuration installer

### Version 0.5

- Optional Codex wrapper
- Improved running/waiting transitions
- Failure detection

### Version 1.0

- Signed and notarized distribution
- Robust update process
- Onboarding and diagnostics
- Stable Codex CLI and Claude Code support

### Later releases

- Codex App Server mode
- Cursor or VS Code extension
- Browser extension
- Remote-agent relay
- Direct response or approval from the menu

## 21. MVP definition of done

The MVP is complete when:

1. The user installs or builds Agent Engine.
2. The app helps configure Codex CLI without losing existing settings.
3. The app detects Claude Code and can install or remove only its own hooks without losing existing settings.
4. The user can connect Codex, Claude Code, or both.
5. The user starts a supported CLI in a project.
6. The user can switch to another application while the agent works.
7. A completion or waiting hook makes that session's dot blink in the floating agent list.
8. A supported permission hook produces the stronger Approval indication.
9. The menu identifies the provider and project needing attention.
10. Clicking the session opens the relevant terminal or safe fallback.
11. The user can silence or handle the alert.
12. Sessions from multiple providers aggregate correctly.
13. The app stores no prompts, responses, transcripts, source code, or tokens.

## 22. Recommended first development session

Complete these tasks in order:

1. Install and verify Xcode, Swift, Git, Codex CLI, and Claude Code.
2. Create the Git repository and macOS SwiftUI project.
3. Add `MenuBarExtra` and the menu-bar-only application configuration.
4. Create temporary text or SF Symbol representations for all states.
5. Add a debug menu that cycles through mock states.
6. Implement the state enum and global priority reducer.
7. Add a timer-driven waiting animation with Reduce Motion handling.
8. Add two mock sessions and verify aggregation.
9. Add the first unit tests for state transitions.
10. Add read-only mock provider discovery results to the settings screen.
11. Commit the working UI prototype before beginning socket integration.

Expected result after the first focused session: a local menu-bar application whose check-engine indicator can demonstrate every planned state using mock data.

## 23. Time estimate

- Functional internal prototype: approximately 4–6 focused development days
- Polished Codex and Claude Code MVP: approximately 2–3 weeks
- Signed, notarized, resilient public release: approximately 4–5 weeks

The most important architectural choices are to normalize all providers into one event model, keep sessions keyed by provider plus external ID, and advertise provider capabilities honestly. Treat a completed Codex turn as `attention_required`; use Claude Code's more specific hooks for running, idle, approval, failure, and end states.
