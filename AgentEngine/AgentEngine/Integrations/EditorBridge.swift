import AppKit
import Darwin
import Foundation

/// VS Code-family editors don't expose their windows or integrated terminals to other apps, so a small
/// companion extension publishes each window's folders and terminal shell PIDs and reveals a terminal
/// on request. Everything is exchanged through files in Agent Engine's Application Support folder.
nonisolated enum EditorBridge {
    enum Editor: String, CaseIterable, Identifiable {
        case cursor
        case vscode

        var id: String { rawValue }

        var displayName: String {
            switch self {
            case .cursor: "Cursor"
            case .vscode: "VS Code"
            }
        }

        var bundleID: String {
            switch self {
            case .cursor: "com.todesktop.230313mzl4w4u92"
            case .vscode: "com.microsoft.VSCode"
            }
        }

        var extensionsDirectory: URL {
            let home = FileManager.default.homeDirectoryForCurrentUser
            switch self {
            case .cursor: return home.appendingPathComponent(".cursor/extensions")
            case .vscode: return home.appendingPathComponent(".vscode/extensions")
            }
        }

        var applicationURL: URL? {
            NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID)
        }

        fileprivate var cliURL: URL? {
            let name = self == .cursor ? "cursor" : "code"
            return applicationURL?.appendingPathComponent("Contents/Resources/app/bin/\(name)")
        }

        static func forBundleID(_ bundleID: String?) -> Editor? {
            allCases.first { $0.bundleID == bundleID }
        }
    }

    struct WindowState: Decodable {
        let workspaceFile: String?
        let workspaceFolders: [String]
        let terminalPIDs: [Int32]
    }

    private struct FocusRequest: Encodable {
        let id: String
        let terminalPID: Int32
        let requestedAt: Double
    }

    static let extensionID = "revenets.agent-engine-bridge"
    static let extensionVersion = "0.1.0"

    private static var windowsDirectory: URL { AppPaths.supportDirectory.appendingPathComponent("editor-windows", isDirectory: true) }
    private static var requestsDirectory: URL { AppPaths.supportDirectory.appendingPathComponent("focus-requests", isDirectory: true) }

    // MARK: - Focusing

    /// Brings the editor window that owns the agent's terminal to the front and reveals that terminal.
    /// Returns false when no window with the bridge extension claims the agent's process tree.
    @MainActor
    static func focus(_ session: AgentSession, in editor: Editor) -> Bool {
        guard let ancestors = session.terminalContext?.processIDs, !ancestors.isEmpty,
              let appURL = editor.applicationURL else { return false }

        for window in liveWindows() {
            guard let shellPID = window.terminalPIDs.first(where: ancestors.contains) else { continue }
            requestReveal(of: shellPID)
            NSRunningApplication.runningApplications(withBundleIdentifier: editor.bundleID).first?.unhide()
            if let path = window.workspaceFile ?? window.workspaceFolders.first {
                // Opening a folder that is already open focuses its existing window.
                NSWorkspace.shared.open([URL(fileURLWithPath: path)], withApplicationAt: appURL,
                                        configuration: NSWorkspace.OpenConfiguration())
            } else {
                NSWorkspace.shared.openApplication(at: appURL, configuration: NSWorkspace.OpenConfiguration())
            }
            return true
        }
        return false
    }

    private static func liveWindows() -> [WindowState] {
        let files = (try? FileManager.default.contentsOfDirectory(at: windowsDirectory, includingPropertiesForKeys: nil)) ?? []
        return files.filter { $0.pathExtension == "json" }.compactMap { url in
            guard let pid = Int32(url.deletingPathExtension().lastPathComponent), kill(pid, 0) == 0 else {
                try? FileManager.default.removeItem(at: url)
                return nil
            }
            guard let data = try? Data(contentsOf: url) else { return nil }
            return try? JSONDecoder().decode(WindowState.self, from: data)
        }
    }

    private static func requestReveal(of terminalPID: Int32) {
        let request = FocusRequest(id: UUID().uuidString, terminalPID: terminalPID,
                                   requestedAt: Date().timeIntervalSince1970 * 1000)
        do {
            try FileManager.default.createDirectory(at: requestsDirectory, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            try JSONEncoder().encode(request).write(to: requestsDirectory.appendingPathComponent("focus.json"), options: .atomic)
        } catch {
            NSLog("Agent Engine: failed to write focus request: \(error)")
        }
    }

    // MARK: - Installation

    static func isExtensionInstalled(in editor: Editor) -> Bool {
        let entries = (try? FileManager.default.contentsOfDirectory(atPath: editor.extensionsDirectory.path)) ?? []
        return entries.contains { $0.hasPrefix("\(extensionID)-\(extensionVersion)") }
    }

    enum InstallError: LocalizedError {
        case editorNotFound(String)
        case commandFailed(String)

        var errorDescription: String? {
            switch self {
            case .editorNotFound(let name): AppLanguage.current.string("%@ is not installed.", name)
            case .commandFailed(let output): AppLanguage.current.string("Installation failed: %@", output)
            }
        }
    }

    static func installExtension(in editor: Editor, extensionsDirectory: URL? = nil) throws {
        guard let cli = editor.cliURL, FileManager.default.isExecutableFile(atPath: cli.path) else {
            throw InstallError.editorNotFound(editor.displayName)
        }
        let workDirectory = FileManager.default.temporaryDirectory.appendingPathComponent("agent-engine-bridge-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: workDirectory) }

        let package = workDirectory.appendingPathComponent("package", isDirectory: true)
        let files: [String: String] = [
            "extension.vsixmanifest": vsixManifest,
            "[Content_Types].xml": contentTypes,
            "extension/package.json": packageJSON,
            "extension/extension.js": extensionJS,
        ]
        for (path, contents) in files {
            let url = package.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try contents.write(to: url, atomically: true, encoding: .utf8)
        }
        let vsix = workDirectory.appendingPathComponent("agent-engine-bridge.vsix")
        try run(URL(fileURLWithPath: "/usr/bin/ditto"), ["-c", "-k", package.path, vsix.path])
        var arguments = ["--install-extension", vsix.path, "--force"]
        if let extensionsDirectory { arguments += ["--extensions-dir", extensionsDirectory.path] }
        try run(cli, arguments)
    }

    private static func run(_ executable: URL, _ arguments: [String]) throws {
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        let output = Pipe()
        process.standardOutput = output
        process.standardError = output
        try process.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw InstallError.commandFailed(String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines))
        }
    }

    // MARK: - Extension sources

    private static let packageJSON = #"""
    {
      "name": "agent-engine-bridge",
      "displayName": "Agent Engine Bridge",
      "description": "Lets the Agent Engine menu-bar app focus the terminal running an AI agent.",
      "publisher": "revenets",
      "version": "0.1.0",
      "engines": { "vscode": "^1.80.0" },
      "categories": ["Other"],
      "activationEvents": ["onStartupFinished"],
      "main": "./extension.js",
      "extensionKind": ["ui"]
    }
    """#

    private static let extensionJS = #"""
    const vscode = require('vscode');
    const fs = require('fs');
    const os = require('os');
    const path = require('path');

    const base = path.join(os.homedir(), 'Library', 'Application Support', 'Agent Engine');
    const windowsDir = path.join(base, 'editor-windows');
    const requestsDir = path.join(base, 'focus-requests');
    const stateFile = path.join(windowsDir, `${process.pid}.json`);
    let lastRequestId = null;

    async function publish() {
      const pids = (await Promise.all(vscode.window.terminals.map((t) => t.processId))).filter(Boolean);
      const workspaceFile = vscode.workspace.workspaceFile;
      const state = {
        workspaceFile: workspaceFile && workspaceFile.scheme === 'file' ? workspaceFile.fsPath : null,
        workspaceFolders: (vscode.workspace.workspaceFolders || [])
          .filter((f) => f.uri.scheme === 'file')
          .map((f) => f.uri.fsPath),
        terminalPIDs: pids,
      };
      fs.mkdirSync(windowsDir, { recursive: true, mode: 0o700 });
      const temporary = `${stateFile}.tmp`;
      fs.writeFileSync(temporary, JSON.stringify(state));
      fs.renameSync(temporary, stateFile);
    }

    async function handleFocusRequest() {
      let request;
      try {
        request = JSON.parse(fs.readFileSync(path.join(requestsDir, 'focus.json'), 'utf8'));
      } catch {
        return;
      }
      if (!request || request.id === lastRequestId || Date.now() - request.requestedAt > 10000) return;
      for (const terminal of vscode.window.terminals) {
        if ((await terminal.processId) === request.terminalPID) {
          lastRequestId = request.id;
          terminal.show(false);
          return;
        }
      }
    }

    function activate(context) {
      const refresh = () => publish().catch(() => {});
      refresh();
      context.subscriptions.push(
        vscode.window.onDidOpenTerminal(refresh),
        vscode.window.onDidCloseTerminal(refresh),
        vscode.workspace.onDidChangeWorkspaceFolders(refresh)
      );
      const heartbeat = setInterval(refresh, 30000);
      context.subscriptions.push({ dispose: () => clearInterval(heartbeat) });

      fs.mkdirSync(requestsDir, { recursive: true, mode: 0o700 });
      const watcher = fs.watch(requestsDir, () => handleFocusRequest().catch(() => {}));
      context.subscriptions.push({ dispose: () => watcher.close() });
    }

    function deactivate() {
      try {
        fs.unlinkSync(stateFile);
      } catch {}
    }

    module.exports = { activate, deactivate };
    """#

    private static let vsixManifest = #"""
    <?xml version="1.0" encoding="utf-8"?>
    <PackageManifest Version="2.0.0" xmlns="http://schemas.microsoft.com/developer/vsx-schema/2011" xmlns:d="http://schemas.microsoft.com/developer/vsx-schema-design/2011">
      <Metadata>
        <Identity Language="en-US" Id="agent-engine-bridge" Version="0.1.0" Publisher="revenets" />
        <DisplayName>Agent Engine Bridge</DisplayName>
        <Description xml:space="preserve">Lets the Agent Engine menu-bar app focus the terminal running an AI agent.</Description>
        <Categories>Other</Categories>
        <Properties>
          <Property Id="Microsoft.VisualStudio.Code.Engine" Value="^1.80.0" />
          <Property Id="Microsoft.VisualStudio.Code.ExtensionKind" Value="ui" />
        </Properties>
      </Metadata>
      <Installation>
        <InstallationTarget Id="Microsoft.VisualStudio.Code" />
      </Installation>
      <Dependencies />
      <Assets>
        <Asset Type="Microsoft.VisualStudio.Code.Manifest" Path="extension/package.json" Addressable="true" />
      </Assets>
    </PackageManifest>
    """#

    private static let contentTypes = #"""
    <?xml version="1.0" encoding="utf-8"?>
    <Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">
      <Default Extension=".json" ContentType="application/json" />
      <Default Extension=".js" ContentType="application/javascript" />
      <Default Extension=".vsixmanifest" ContentType="text/xml" />
    </Types>
    """#
}
