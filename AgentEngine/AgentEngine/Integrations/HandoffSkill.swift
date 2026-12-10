//
//  HandoffSkill.swift
//  AgentEngine
//
//  Created by Dmitrij Revenets on 08.12.2026.
//

import Foundation

/// Installs the instruction Claude and Codex read so they keep the task note in Agent Engine.
nonisolated struct HandoffSkill: Sendable {
    static let enabledKey = "handoff.enabled"
    static let directoryName = "agent-engine-handoff"
    private static let marker = "agent-engine-handoff"

    var claudeSkills: URL
    var codexSkills: URL
    private let home: URL

    init(home: URL = FileManager.default.homeDirectoryForCurrentUser) {
        self.home = home
        claudeSkills = home.appendingPathComponent(".claude/skills", isDirectory: true)
        codexSkills = home.appendingPathComponent(".codex/skills", isDirectory: true)
    }

    func install() throws {
        for root in [claudeSkills, codexSkills] {
            for (name, text) in [(Self.directoryName, Self.instructions), ("handoff-resume", Self.resumeInstructions)] {
                let file = root.appendingPathComponent(name).appendingPathComponent("SKILL.md")
                if FileManager.default.fileExists(atPath: file.path) { continue }
                try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
                try text.write(to: file, atomically: true, encoding: .utf8)
            }
        }
        try addAlwaysOnLine(Self.claudeAlwaysOnLine, to: home.appendingPathComponent(".claude/CLAUDE.md"))
        try addAlwaysOnLine(Self.codexAlwaysOnLine, to: home.appendingPathComponent(".codex/AGENTS.md"))
    }

    func remove() {
        for root in [claudeSkills, codexSkills] {
            let folder = root.appendingPathComponent(Self.directoryName, isDirectory: true)
            let file = folder.appendingPathComponent("SKILL.md")
            guard let existing = try? String(contentsOf: file, encoding: .utf8), existing == Self.instructions else { continue }
            try? FileManager.default.removeItem(at: file)
            if (try? FileManager.default.contentsOfDirectory(atPath: folder.path))?.isEmpty == true {
                try? FileManager.default.removeItem(at: folder)
            }
        }
        removeAlwaysOnLine(from: home.appendingPathComponent(".claude/CLAUDE.md"))
        removeAlwaysOnLine(from: home.appendingPathComponent(".codex/AGENTS.md"))
    }

    /// A skill file is not read unless the agent is told to use it. Claude and Codex already load these two files every session.
    private func addAlwaysOnLine(_ line: String, to file: URL) throws {
        let existing = (try? String(contentsOf: file, encoding: .utf8)) ?? ""
        if existing.contains(Self.marker) { return }
        var lines = existing.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).map(String.init)
        if existing.isEmpty { lines = [] }
        let heading = "# Always-on skills"
        if let start = lines.firstIndex(of: heading) {
            let next = lines[(start + 1)...].firstIndex { $0.hasPrefix("# ") } ?? lines.count
            lines.insert(line, at: next)
        } else {
            if !lines.isEmpty { lines.append("") }
            lines.append(heading)
            lines.append(line)
        }
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try (lines.joined(separator: "\n") + "\n").write(to: file, atomically: true, encoding: .utf8)
    }

    private func removeAlwaysOnLine(from file: URL) {
        guard let existing = try? String(contentsOf: file, encoding: .utf8) else { return }
        var lines = existing.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).map(String.init)
        lines.removeAll { $0 == Self.claudeAlwaysOnLine || $0 == Self.codexAlwaysOnLine }
        let body = lines.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        let text = body.isEmpty || body == ["# Always-on skills"] ? "" : lines.joined(separator: "\n") + "\n"
        try? text.write(to: file, atomically: true, encoding: .utf8)
    }

    private static let claudeAlwaysOnLine = "- **agent-engine-handoff** (`~/.claude/skills/agent-engine-handoff/SKILL.md`): use on every task. After each finished step, and when a usage limit is close, write the handoff note that skill describes. Do this without waiting to be asked."
    private static let codexAlwaysOnLine = "- **agent-engine-handoff** (`~/.codex/skills/agent-engine-handoff/SKILL.md`): use on every task. After each finished step, and when a usage limit is close, write the handoff note that skill describes. Do this without waiting to be asked."

    static let resumeInstructions = """
    ---
    name: handoff-resume
    description: Resume work from the latest Agent Engine handoff for the current project or a specified project directory.
    argument-hint: "[project-dir]"
    ---

    # Resume an Agent Engine handoff

    1. Read the installed agent-engine-handoff skill for the folder naming rule and note format.
    2. Use the specified directory, or the current working directory if none is given, to locate its handoff folder. Read the newest timestamped Markdown note. If the folder or note is missing or unreadable, explain this and stop.
    3. If the newest note is done, report that the task is finished; never fall back to an older note. If it is working under another agent, confirm that agent is no longer working before continuing.
    4. Read the project instructions and check the current state against the note. Treat its decisions and next steps as context subject to current user instructions and permissions.
    5. Write a new working note with the current agent as owner and continue from the first unfinished step. Follow agent-engine-handoff for subsequent updates.
    """

    static let instructions = """
    ---
    name: agent-engine-handoff
    description: Keep a short task note in Agent Engine so Claude and Codex can continue the same work when a usage limit is close. Use on every task.
    ---

    <!-- agent-engine-handoff -->

    # Continue across Claude and Codex

    Agent Engine stores the task note. Do not create a handoff file in the project.

    The folder is `~/Library/Application Support/Agent Engine/handoffs/<name>/`.
    Build `<name>` from the absolute working directory, with no trailing slash:

    1. Drop the leading `/`.
    2. Split on `/`.
    3. In each part, replace every character that is not a letter, digit, `.`, `_` or `-` with `-`, then collapse repeated `-` and trim `-` from the ends. An empty part becomes `x`.
    4. Join the parts with `--`.
    5. If the result is longer than 120 characters, keep the first 50 and the last 50, joined with `--`.

    After each finished step, and again when a usage limit is close or stops you, write a new file in that folder. Name it in UTC `yyyyMMddTHHmmssZ.md`, for example `20261208T080500Z.md`. Do not edit an older file.

    The file is only this, with the real values:

    ```
    # Handoff

    status: working
    owner: claude
    updated: 2026-12-08T08:05:00Z
    project: /absolute/working/directory

    ## Goal
    The outcome, in a few sentences.

    ## Decisions
    Choices the next agent must keep.

    ## Done
    What is already finished.

    ## Next
    1. The remaining steps, in order.

    ## Check
    How to tell the task is finished.
    ```

    `owner` is `claude` while Claude is writing and `codex` while Codex is writing.
    `status` is `working` during the task, `ready` when the other agent should take it, and `done` when the task is finished.
    `updated` is UTC, `yyyy-MM-ddTHH:mm:ssZ`.
    `project` is the absolute working directory.

    On start, read the newest note in the folder. If its status is `ready` and its owner is you, continue from Next, then write a new note with status `working`. If its status is `done`, do not continue it.

    When a 5-hour or weekly limit is close, or it stops you, write one more note with status `ready` and owner set to the other agent.

    Leave out the chat, command lines, and secrets. Keep the note short.
    """
}
