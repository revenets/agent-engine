import Darwin
import Foundation

enum TerminalDetector {
    /// Codex runs hooks from its detached `codex app-server` daemon, so the hook's own ancestry and
    /// environment say nothing about the terminal. In that case the interactive agent process with
    /// the same working directory is located and used instead.
    static func current(providerID: ProviderID? = nil,
                        workingDirectory: String? = nil,
                        environment: [String: String] = ProcessInfo.processInfo.environment) -> TerminalContext {
        let ancestry = processAncestry(startingAt: getppid())
        if ancestry.tty == nil, let providerID, let workingDirectory,
           let client = interactiveClient(named: executableName(for: providerID), workingDirectory: workingDirectory) {
            let clientAncestry = processAncestry(startingAt: client)
            return TerminalContext(applicationBundleID: bundleID(from: processEnvironment(of: client)),
                                   tty: clientAncestry.tty,
                                   processIDs: clientAncestry.processIDs)
        }
        return TerminalContext(applicationBundleID: bundleID(from: environment),
                               tty: ancestry.tty,
                               processIDs: ancestry.processIDs)
    }

    /// `__CFBundleIdentifier` is inherited from the app that launched the shell and is more reliable
    /// than `TERM_PROGRAM`, which editors such as Cursor sometimes leave set to another terminal's value.
    static func bundleID(from environment: [String: String]) -> String? {
        if let bundleID = environment["__CFBundleIdentifier"], !bundleID.isEmpty,
           bundleID != Bundle.main.bundleIdentifier {
            return bundleID
        }
        switch environment["TERM_PROGRAM"] {
        case "Apple_Terminal": return "com.apple.Terminal"
        case "iTerm.app": return "com.googlecode.iterm2"
        case "WarpTerminal": return "dev.warp.Warp-Stable"
        case "ghostty": return "com.mitchellh.ghostty"
        case "vscode": return "com.microsoft.VSCode"
        default: return nil
        }
    }

    private static func executableName(for providerID: ProviderID) -> String? {
        providerID == .codex ? "codex" : nil
    }

    private static func processAncestry(startingAt start: pid_t) -> (tty: String?, processIDs: [Int32]) {
        var tty: String?
        var processIDs: [Int32] = []
        var pid = start
        while pid > 1, processIDs.count < 16, let info = processInfo(pid) {
            processIDs.append(pid)
            if tty == nil, let name = ttyName(info) { tty = name }
            pid = info.kp_eproc.e_ppid
        }
        return (tty, processIDs)
    }

    private static func interactiveClient(named name: String?, workingDirectory: String) -> pid_t? {
        guard let name else { return nil }
        let target = URL(fileURLWithPath: workingDirectory).resolvingSymlinksInPath().path
        let uid = getuid()

        let count = proc_listallpids(nil, 0)
        guard count > 0 else { return nil }
        var pids = [pid_t](repeating: 0, count: Int(count) + 64)
        let filled = proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.stride))
        guard filled > 0 else { return nil }

        let candidates = pids.prefix(Int(filled)).filter { pid in
            guard pid > 1, let info = processInfo(pid), info.kp_eproc.e_ucred.cr_uid == uid,
                  ttyName(info) != nil, executablePath(of: pid)?.split(separator: "/").last == Substring(name),
                  let cwd = currentDirectory(of: pid)
            else { return false }
            return URL(fileURLWithPath: cwd).resolvingSymlinksInPath().path == target
        }
        // With several clients in one directory the session can't be told apart; prefer the newest.
        return candidates.max { startTime(of: $0) < startTime(of: $1) }
    }

    // MARK: - libproc / sysctl helpers

    private static func processInfo(_ pid: pid_t) -> kinfo_proc? {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        guard sysctl(&mib, u_int(mib.count), &info, &size, nil, 0) == 0, size > 0 else { return nil }
        return info
    }

    private static func ttyName(_ info: kinfo_proc) -> String? {
        let device = info.kp_eproc.e_tdev
        guard device != -1, let name = devname(device, S_IFCHR) else { return nil }
        return "/dev/" + String(cString: name)
    }

    private static func startTime(of pid: pid_t) -> Double {
        guard let info = processInfo(pid) else { return 0 }
        let start = info.kp_proc.p_starttime
        return Double(start.tv_sec) + Double(start.tv_usec) / 1_000_000
    }

    private static func executablePath(of pid: pid_t) -> String? {
        var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)
        guard proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0 else { return nil }
        return String(cString: buffer)
    }

    private static func currentDirectory(of pid: pid_t) -> String? {
        var info = proc_vnodepathinfo()
        let size = Int32(MemoryLayout<proc_vnodepathinfo>.stride)
        guard proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &info, size) == size else { return nil }
        return withUnsafeBytes(of: info.pvi_cdir.vip_path) { bytes in
            String(cString: bytes.bindMemory(to: CChar.self).baseAddress!)
        }
    }

    /// Reads another same-user process's environment from `KERN_PROCARGS2`
    /// (layout: argc, executable path, argv strings, then environment strings).
    private static func processEnvironment(of pid: pid_t) -> [String: String] {
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > MemoryLayout<Int32>.size else { return [:] }
        var buffer = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, 3, &buffer, &size, nil, 0) == 0 else { return [:] }

        let argc = buffer.withUnsafeBytes { $0.load(as: Int32.self) }
        var strings = buffer[MemoryLayout<Int32>.size..<size]
            .split(separator: 0, omittingEmptySubsequences: true)
            .map { String(decoding: $0, as: UTF8.self) }
        guard strings.count > Int(argc) else { return [:] }
        strings.removeFirst(Int(argc) + 1)

        var environment: [String: String] = [:]
        for entry in strings {
            guard let separator = entry.firstIndex(of: "=") else { continue }
            environment[String(entry[..<separator])] = String(entry[entry.index(after: separator)...])
        }
        return environment
    }
}
