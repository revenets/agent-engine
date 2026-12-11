# Handoff notes for Claude and Codex

Agent Engine can install skills that help Claude Code and Codex keep short task notes outside the project. The Handoffs window shows the saved notes by project. Continuing in another agent is a manual action: start or select an agent in the project and invoke `/handoff-resume` in Claude or `$handoff-resume` in Codex. No limit dialog or agent session is created automatically.

## Settings and setup

Turn on **Handoff notes** in Settings. This installs `agent-engine-handoff` and `handoff-resume` in each agent's skill directory when their files do not already exist. Existing skill files are not overwritten. The app also adds an always-on instruction for the note-writing skill to the agent's global instructions if one is not already present. Installation does not depend on agent hooks being connected: it works before either agent is connected to Agent Engine.

Open sessions may not see new skills immediately. Reload skills in Claude or restart Codex. Permissions and other agent prompts may still require attention. A skill is an instruction to the agent, so writing and resuming notes cannot be guaranteed if the agent does not follow it.

Turning the switch off removes the app's unmodified note-writing skill and its own always-on instruction. Existing customized skills, resume skills, and saved notes remain.

## Notes and history

Notes are stored in `~/Library/Application Support/Agent Engine/handoffs/`, grouped by project. Each records the task goal, decisions, completed and next steps, and checks. Status can be `working`, `ready`, or `done`. A `done` note closes the task; the resume skill should not fall back to an older note. When another agent is still working on a note, coordinate before taking it over.

Open **Handoffs** from the menu bar while the setting is enabled. Expand or collapse project sections to browse their notes, and select a note to inspect or delete it. The history retains at most five notes per project; older notes are removed when the store is read.
