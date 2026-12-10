//
//  HandoffTests.swift
//  AgentEngineTests
//
//  Created by Dmitrij Revenets on 08.12.2026.
//

import XCTest
@testable import AgentEngine

final class HandoffTests: XCTestCase {
    func testFolderNameFollowsTheSharedRule() {
        XCTAssertEqual(
            HandoffStore.folderName(forProjectPath: "/Users/Revenets_1/Desktop/piparo/smartcoach"),
            "Users--Revenets_1--Desktop--piparo--smartcoach"
        )
        XCTAssertEqual(
            HandoffStore.folderName(forProjectPath: "/tmp/my project"),
            "tmp--my-project"
        )
        let long = "/" + String(repeating: "a", count: 200)
        XCTAssertEqual(HandoffStore.folderName(forProjectPath: long).count, 102)
    }

    func testNoteRoundTripAndNewestFirst() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = HandoffStore(directory: root)
        let project = "/tmp/my project"
        let folder = root.appendingPathComponent(HandoffStore.folderName(forProjectPath: project), isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let older = HandoffNote(status: .working, owner: .claude,
                                updated: Date(timeIntervalSince1970: 1_700_000_000), project: project,
                                goal: "Ship it", decisions: "Keep the tab", done: "Widget", next: "1. Check", check: "Click")
        let newer = HandoffNote(status: .ready, owner: .codex,
                                updated: Date(timeIntervalSince1970: 1_700_000_100), project: project,
                                goal: "Ship it", decisions: "", done: "", next: "", check: "")
        try older.markdown().write(to: folder.appendingPathComponent("older.md"), atomically: true, encoding: .utf8)
        try newer.markdown().write(to: folder.appendingPathComponent("newer.md"), atomically: true, encoding: .utf8)
        try "not a note".write(to: folder.appendingPathComponent("noise.md"), atomically: true, encoding: .utf8)

        let notes = store.notes()
        XCTAssertEqual(notes.map(\.status), [.ready, .working])
        XCTAssertEqual(notes.first?.owner, .codex)
        XCTAssertEqual(notes.last?.goal, "Ship it")

        try store.delete(notes[0])
        XCTAssertEqual(store.notes().count, 1)
        try store.deleteProject(at: project)
        XCTAssertTrue(store.notes().isEmpty)
    }

    func testOlderNotesAreDroppedPastTheCap() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = HandoffStore(directory: root)
        let project = "/tmp/my project"
        let folder = root.appendingPathComponent(HandoffStore.folderName(forProjectPath: project), isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let count = HandoffStore.notesKeptPerProject + 1
        for index in 0..<count {
            let note = HandoffNote(status: .working, owner: .claude,
                                   updated: Date(timeIntervalSince1970: TimeInterval(1_700_000_000 + index)),
                                   project: project, goal: "\(index)", decisions: "", done: "", next: "", check: "")
            try note.markdown().write(to: folder.appendingPathComponent("\(index).md"), atomically: true, encoding: .utf8)
        }

        let notes = store.notes()
        XCTAssertEqual(notes.count, HandoffStore.notesKeptPerProject)
        XCTAssertEqual(notes.first?.goal, "\(count - 1)")
        XCTAssertEqual(notes.last?.goal, "1")
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.appendingPathComponent("0.md").path))
    }

    func testSkillInstallAndRemoveTouchesOnlyItsOwnFile() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let instructions = home.appendingPathComponent(".claude/CLAUDE.md")
        try FileManager.default.createDirectory(at: instructions.deletingLastPathComponent(), withIntermediateDirectories: true)
        try "# Always-on skills\n- **napkin** (`~/.claude/skills/napkin/SKILL.md`): use every session.\n".write(
            to: instructions, atomically: true, encoding: .utf8)
        let skill = HandoffSkill(home: home)
        try skill.install()
        let claude = home.appendingPathComponent(".claude/skills/agent-engine-handoff/SKILL.md")
        let codex = home.appendingPathComponent(".codex/skills/agent-engine-handoff/SKILL.md")
        XCTAssertTrue(FileManager.default.fileExists(atPath: claude.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: codex.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: home.appendingPathComponent(".claude/skills/handoff-resume/SKILL.md").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: home.appendingPathComponent(".codex/skills/handoff-resume/SKILL.md").path))

        let foreign = home.appendingPathComponent(".claude/skills/other/SKILL.md")
        try FileManager.default.createDirectory(at: foreign.deletingLastPathComponent(), withIntermediateDirectories: true)
        try "keep me".write(to: foreign, atomically: true, encoding: .utf8)
        let text = try String(contentsOf: instructions, encoding: .utf8)
        XCTAssertTrue(text.contains("agent-engine-handoff"))
        XCTAssertTrue(text.contains("napkin"))

        skill.remove()
        XCTAssertFalse(FileManager.default.fileExists(atPath: claude.path))
        XCTAssertEqual(try String(contentsOf: foreign, encoding: .utf8), "keep me")
        let remaining = try String(contentsOf: instructions, encoding: .utf8)
        XCTAssertFalse(remaining.contains("agent-engine-handoff"))
        XCTAssertTrue(remaining.contains("napkin"))
    }

    func testExistingCustomizedSkillAndInstructionsSurviveToggle() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let skillFile = home.appendingPathComponent(".codex/skills/agent-engine-handoff/SKILL.md")
        let resumeFile = home.appendingPathComponent(".codex/skills/handoff-resume/SKILL.md")
        let instructions = home.appendingPathComponent(".codex/AGENTS.md")
        try FileManager.default.createDirectory(at: skillFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: resumeFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        try "<!-- agent-engine-handoff -->\nMy custom instructions".write(to: skillFile, atomically: true, encoding: .utf8)
        try "My resume skill".write(to: resumeFile, atomically: true, encoding: .utf8)
        try "# My instructions\nUse agent-engine-handoff as needed.\n".write(to: instructions, atomically: true, encoding: .utf8)
        let skill = HandoffSkill(home: home)
        try skill.install()
        skill.remove()
        XCTAssertEqual(try String(contentsOf: skillFile, encoding: .utf8), "<!-- agent-engine-handoff -->\nMy custom instructions")
        XCTAssertEqual(try String(contentsOf: resumeFile, encoding: .utf8), "My resume skill")
        XCTAssertTrue(try String(contentsOf: instructions, encoding: .utf8).contains("Use agent-engine-handoff as needed."))
    }

}
