// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import Darwin
import Foundation

/// What the kernel tells about one process of the user.
struct LocalProcess: Equatable {
    let pid: Int32
    let parent: Int32
    let folder: String
    let executable: String
    let arguments: [String]
    /// Only the variables in `LocalProjectsSupport.keptVariables`.
    let environment: [String: String]
}

/// A command as it can be run again.
struct LocalProjectCommand: Codable, Equatable {
    let folder: String
    let arguments: [String]
    /// The search path the command had, which a terminal sets up in files a
    /// plain login shell does not read.
    let searchPath: String?
}

/// Programs that were started by hand in one folder and listen on a port.
struct LocalProject: Codable, Equatable, Identifiable {
    let folder: String
    let commands: [LocalProjectCommand]
    let ports: [Int]
    var id: String { folder }
}

struct LocalProjectRow: Equatable, Identifiable {
    let project: LocalProject
    let name: String
    let isRunning: Bool
    let isPinned: Bool
    var id: String { project.folder }
}

enum LocalProjectsSupport {
    struct Running: Equatable {
        var project: LocalProject
        /// The processes that were started by hand; everything else is below them.
        var roots: [Int32]
    }

    private enum Role {
        /// An app, terminal or agent that projects are started from.
        case host
        /// A shell that only carries another command.
        case carrier
        case program
    }

    static let launcherVariable = "__PYVENV_LAUNCHER__"
    static let keptVariables: Set<String> = ["PATH", launcherVariable]

    private static let shells: Set<String> = ["sh", "bash", "zsh", "dash", "ksh", "tcsh", "csh", "fish"]
    /// Programs that live in a project folder without being the project.
    private static let hosts: Set<String> = [
        "login", "tmux", "screen", "zellij", "vim", "nvim", "emacs",
        "claude", "codex", "gemini", "opencode", "cursor-agent", "adb",
    ]
    /// The debugger port of Node, which is no page to open.
    private static let debuggerPort = 9229
    private static let firstTemporaryPort = 49152

    // MARK: Finding projects

    /// - Parameters:
    ///   - listening: the TCP ports each process listens on.
    ///   - jobs: processes launchd runs as jobs, which have their own section.
    static func running(listening: [Int32: Set<Int>], jobs: Set<Int32>, home: String,
                        process: (Int32) -> LocalProcess?) -> [Running] {
        var found: [String: (roots: [LocalProcess], ports: Set<Int>)] = [:]
        for (pid, ports) in listening.sorted(by: { $0.key < $1.key }) {
            guard let root = root(of: pid, jobs: jobs, home: home, process: process) else { continue }
            var entry = found[root.folder] ?? ([], [])
            if !entry.roots.contains(where: { $0.pid == root.pid }) { entry.roots.append(root) }
            entry.ports.formUnion(ports)
            found[root.folder] = entry
        }
        return found.map { folder, entry in
            let roots = entry.roots.sorted { $0.pid < $1.pid }
            return Running(project: LocalProject(folder: folder, commands: roots.map(command(of:)),
                                                 ports: stablePorts(entry.ports)),
                           roots: roots.map(\.pid))
        }
        .sorted { $0.project.folder < $1.project.folder }
    }

    /// The highest program above a listener that still works in its folder: the
    /// command someone typed. Nil when launchd runs it or it is no project.
    private static func root(of pid: Int32, jobs: Set<Int32>, home: String,
                             process: (Int32) -> LocalProcess?) -> LocalProcess? {
        guard var current = process(pid), role(of: current) != .host,
              isProject(folder: current.folder, home: home) else { return nil }
        var root: LocalProcess?
        var inFolder = true
        var seen: Set<Int32> = []
        while seen.insert(current.pid).inserted {
            let role = role(of: current)
            if role == .host { break }
            if jobs.contains(current.pid) { return nil }
            if inFolder, role == .program { root = current }
            guard current.parent > 1, let parent = process(current.parent) else { break }
            // Above the folder only a launchd job is still of interest.
            inFolder = inFolder && isProject(folder: parent.folder, home: home)
                && (current.folder == parent.folder || current.folder.hasPrefix(parent.folder + "/"))
            current = parent
        }
        return root
    }

    /// Folders of the user, without the ones programs keep for themselves.
    static func isProject(folder: String, home: String) -> Bool {
        if folder.hasPrefix("/Volumes/") { return true }
        guard folder.hasPrefix(home + "/"),
              let first = folder.dropFirst(home.count + 1).split(separator: "/").first else { return false }
        return first != "Library" && !first.hasPrefix(".")
    }

    private static func role(of process: LocalProcess) -> Role {
        let path = process.executable.lowercased()
        if path.contains(".app/contents/") || path.contains(".appbundle/"), !isFrameworkPython(process.executable) {
            return .host
        }
        var name = ((process.arguments.first ?? "") as NSString).lastPathComponent
        if name.hasPrefix("-") { name.removeFirst() }
        let names: Set<String> = [name, (process.executable as NSString).lastPathComponent]
        if !names.isDisjoint(with: hosts) { return .host }
        guard !names.isDisjoint(with: shells) else { return .program }
        var takesValue = false
        for argument in process.arguments.dropFirst() {
            if takesValue { takesValue = false; continue }
            guard argument.hasPrefix("-") || argument.hasPrefix("+") else { return .program }
            if !argument.hasPrefix("--"), argument.contains("c") { return .carrier }
            takesValue = argument == "-o" || argument == "+o"
        }
        return .host
    }

    /// Python is itself an app inside its framework, and Apple's copy is also
    /// inside Xcode.
    private static func isFrameworkPython(_ executable: String) -> Bool {
        executable.contains("/Python.framework/") || executable.contains("/Python3.framework/")
    }

    static func command(of process: LocalProcess) -> LocalProjectCommand {
        var arguments = process.arguments
        if isFrameworkPython(process.executable), !arguments.isEmpty,
           let launcher = process.environment[launcherVariable], launcher.hasPrefix("/") {
            // The interpreter that was asked for, which also names the virtual
            // environment and outlives an update of the framework.
            arguments[0] = launcher
        } else if let title = arguments.first, title.contains(" "), title != process.executable,
                  arguments.dropFirst().allSatisfy(\.isEmpty) {
            // npm and others write their whole command over the first argument.
            arguments = title.split(separator: " ").map(String.init)
        }
        return LocalProjectCommand(folder: process.folder, arguments: arguments,
                                   searchPath: process.environment["PATH"])
    }

    /// Ports that will be the same next time, when there are any.
    static func stablePorts(_ ports: Set<Int>) -> [Int] {
        let stable = ports.filter { $0 < firstTemporaryPort && $0 != debuggerPort }
        return (stable.isEmpty ? ports : stable).sorted()
    }

    // MARK: The list

    /// Running projects first. A pinned project keeps the commands it was
    /// pinned with, and shows the ports it has now.
    static func rows(running: [LocalProject], pinned: [LocalProject]) -> [LocalProjectRow] {
        var projects = running.map { (project: $0, isRunning: true) }
        for pin in pinned where !running.contains(where: { $0.folder == pin.folder }) {
            projects.append((pin, false))
        }
        let names = Dictionary(grouping: projects) { ($0.project.folder as NSString).lastPathComponent }
        return projects.map { entry in
            let folder = entry.project.folder as NSString
            var name = folder.lastPathComponent
            if names[name, default: []].count > 1 {
                name = "\((folder.deletingLastPathComponent as NSString).lastPathComponent)/\(name)"
            }
            return LocalProjectRow(project: entry.project, name: name, isRunning: entry.isRunning,
                                   isPinned: pinned.contains { $0.folder == entry.project.folder })
        }
        .sorted {
            if $0.isRunning != $1.isRunning { return $0.isRunning }
            return $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
    }

    static func pageURL(port: Int) -> URL? { URL(string: "http://localhost:\(port)") }

    // MARK: Starting

    static let pidMarker = "vorssaint-pid "

    /// Runs one command below a login shell that ends at once, so the command
    /// belongs to launchd and outlives this app. Every value travels as an
    /// argument and is never read as shell text.
    static func launchArguments(for command: LocalProjectCommand, log: String) -> [String] {
        let script = """
        (cd -- "$1" || exit 1; [ -n "$2" ] && export PATH="$2"; shift 3; exec "$@") >>"$3" 2>&1 </dev/null &
        print -r -- "\(pidMarker)$!"
        """
        return ["-lc", script, "zsh", command.folder, command.searchPath ?? "", log] + command.arguments
    }

    static func launchedPid(in output: String) -> Int32? {
        output.split(separator: "\n").last { $0.hasPrefix(pidMarker) }
            .flatMap { Int32($0.dropFirst(pidMarker.count)) }
    }

    /// One log per folder: two folders can share a name.
    static func logName(for folder: String) -> String {
        let hash = folder.utf8.reduce(UInt32(2_166_136_261)) { ($0 ^ UInt32($1)) &* 16_777_619 }
        return "\((folder as NSString).lastPathComponent)-\(String(hash, radix: 16)).log"
    }

    // MARK: Reading the kernel's answers

    /// The arguments and kept variables in a `KERN_PROCARGS2` answer: the
    /// argument count, the executable, padding, then the strings one by one.
    static func parseArguments(_ bytes: [UInt8]) -> (arguments: [String], environment: [String: String])? {
        guard bytes.count > 4 else { return nil }
        let count = Int(bytes.withUnsafeBytes { $0.loadUnaligned(as: Int32.self) })
        guard count > 0, count < bytes.count else { return nil }
        var index = 4
        while index < bytes.count, bytes[index] != 0 { index += 1 }
        while index < bytes.count, bytes[index] == 0 { index += 1 }
        var arguments: [String] = []
        var environment: [String: String] = [:]
        while index < bytes.count {
            let end = bytes[index...].firstIndex(of: 0) ?? bytes.count
            let text = String(decoding: bytes[index..<end], as: UTF8.self)
            index = end + 1
            if arguments.count < count {
                arguments.append(text)
            } else if text.isEmpty {
                break
            } else if let separator = text.firstIndex(of: "=") {
                let name = String(text[..<separator])
                if keptVariables.contains(name) { environment[name] = String(text[text.index(after: separator)...]) }
            }
        }
        return arguments.count == count ? (arguments, environment) : nil
    }
}
