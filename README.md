# Agent Engine

A small macOS menu-bar app that keeps an eye on your coding agents — **Claude Code** and **Codex CLI** — so you can work on something else while they run.

Every running agent session gets a row in a floating list:

| Status | Meaning | Sound |
|---|---|---|
| Working | The agent is busy | — |
| Done (green) | The turn finished; your move | `success` |
| Waiting for you / Needs approval (blinking) | The agent asked a question or needs a permission | `warning` |
| Failed (blinking) | The request failed, e.g. a usage limit was hit | `error` |
| Idle | Session open, nothing happening | — |
| Disconnected | No news from a "Working" agent for 30 minutes | — |

Each row shows the project name and its context usage. The provider header shows shared plan limits such as `5h 46%` and `7d 69%`.

**Clicking a row** brings you to that agent's terminal: the exact Terminal or iTerm2 tab, or the right window and terminal in Cursor / VS Code. It also clears a Done status; the small button on a waiting or failed row resets it without switching apps.
Clicking a standalone Claude background row opens its project folder.

Sessions disappear by themselves when the agent exits.
Busy Claude forks appear in the parent row’s background-task count. When the parent closes, a fork can appear on the project’s only open Claude tab. The row shows **Working** and the counter’s tooltip shows **Working in background**. A busy background session gets its own row when there is no clear tab match.
The tooltip distinguishes background subagents from separate background sessions. When a turn pauses with subagents in flight, **Done** waits for the parent’s next completion or idle signal.
The shell icon includes background shells from the interactive session and its forks.

## How it works

- The app installs **hooks** into the agents' own config (`~/.claude/settings.json`, `~/.codex/hooks.json`). On each agent event the hook runs the app's binary (`AgentEngine hook <provider>`), which drops a small JSON file into `~/Library/Application Support/Agent Engine/inbox`. The running app watches that folder.
- For Claude Code it also installs a **status line** command (only if you don't have one already) to read context and plan usage.
- Hooks never print anything and always exit successfully, so they can't disturb an agent.
- **Privacy:** Agent Engine stores usage numbers and allow-listed metadata such as model IDs, event types, session IDs, project folders, and terminal information. It checks the end of a Claude Code session's local transcript for model IDs and interruption metadata. It does not extract or save prompt or response text.

## Requirements

- macOS 14.6 or later
- Xcode 16 or later (the project was last built with Xcode 27), with its command-line tools selected:
  `sudo xcode-select -s /Applications/Xcode.app`
- Claude Code and/or Codex CLI

## Install

```bash
git clone <repo-url> agent_engine
cd agent_engine
./scripts/install.sh
```

The script builds a Release copy, installs it to `/Applications/AgentEngine.app` (replacing and quitting any running copy) and launches it. Run it again after pulling changes.

### Code signing

The project is set up with the original author's Apple team, so on another Mac pick one of:

```bash
# Your own team (find the ID in Xcode → Settings → Accounts, or developer.apple.com → Membership)
DEVELOPMENT_TEAM=ABCDE12345 ./scripts/install.sh

# No Apple developer account: sign for this Mac only
AD_HOC=1 ./scripts/install.sh
```

With ad-hoc signing macOS may ask again for the Terminal/iTerm2 automation permission after each reinstall, because every build gets a new signature.

## First-run setup

Click the Agent Engine icon in the menu bar → **Settings…**

1. **Agents** — click **Connect** for Claude Code and/or Codex CLI. Your existing config is backed up next to it (`*.agent-engine-backup`) before anything is changed.
   - Codex: after connecting, run `/hooks` inside Codex once and trust the Agent Engine hooks.
   - If Codex is not found automatically, use **Codex executable for plan limits** in Settings → Agents to select it. A previously selected path remains visible and can be reset.
   - Agents that were already running pick the hooks up when restarted.
2. **Editor terminals** — if you run agents in Cursor or VS Code terminals, click **Install** to add the small companion extension, then reload the editor windows. It lets a click jump to the exact window and terminal.
3. **General** — optionally enable *Launch at login*, turn the floating list or sounds off, or reset the list's position and size.

The first time you click a row for an agent in Terminal or iTerm2, macOS asks whether Agent Engine may control that app. Allow it so the right tab is selected (System Settings → Privacy & Security → Automation).

Connect from the copy in `/Applications`: hooks point at the app that installed them, and Settings shows **Repair** if they point at a different copy.

## Using the floating list

- **Move:** drag it anywhere, including next to or over the Dock. The position is remembered.
- **Resize:** drag any edge or corner; text scales with it.
- **Several displays:** the list stays on the display you dragged it to. To have it follow you, turn on Settings → *Show the agent widget on the active display*: the list then moves to the display of the window you are working in and keeps its corner there. Dragged onto another display, it stays there until you switch.
- **Hide:** Settings → *Show floating agent list*. The menu-bar panel shows the same list.

## Development

Open `AgentEngine/AgentEngine.xcodeproj` in Xcode and run the **AgentEngine** scheme, or from the terminal:

```bash
cd AgentEngine
xcodebuild test -project AgentEngine.xcodeproj -scheme AgentEngine -destination 'platform=macOS'
```

Project layout (`AgentEngine/AgentEngine/`):

| Folder | Contents |
|---|---|
| `App/` | Entry point (app vs. `hook` / `statusline` commands) and service wiring |
| `Domain/` | Sessions, events, states, usage models |
| `Integrations/` | Hook parsing and installation, terminal detection, tab focusing, editor extension |
| `Services/` | Session store, persistence, usage, inbox watcher, floating widget, sounds |
| `UI/` | Menu-bar panel, settings, floating list views |
| `Resources/Sounds/` | Status sounds |

Background design notes are in [`docs/`](docs/).

Debug builds run from Xcode's build folder; connect hooks from the `/Applications` copy installed by the script, not from a debug run.

## Uninstall

1. Settings → **Disconnect** each agent (removes only Agent Engine's hooks and status line).
2. Quit the app and delete `/Applications/AgentEngine.app`.
3. Optionally remove `~/Library/Application Support/Agent Engine`, and the editor extension from Cursor / VS Code.

## Troubleshooting

- **Rows stay on "Working" or never appear** — check Settings → Agents shows *Connected*; restart the agent; for Codex, re-run `/hooks` and trust the hooks.
- **`default.profraw` files appear in your projects** — the installed copy was built with code coverage. Reinstall with `./scripts/install.sh`, which refuses to install an instrumented build.
- **Clicking a row doesn't switch to the tab** — allow Agent Engine under System Settings → Privacy & Security → Automation; for editors, install the extension and reload the window.
