// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import Foundation

/// One launchd job described by a property list in the user's LaunchAgents folder.
struct BackgroundJob: Identifiable, Equatable {
    enum State: Equatable {
        case running(pid: Int32)
        /// Loaded, not running, and its last run ended well or never happened.
        case waiting
        /// Loaded, not running, and its last run ended with this status. A
        /// negative status is the signal that ended it.
        case failed(status: Int32)
        /// launchd does not know the job until it is started or the next login.
        case off
    }

    let label: String
    let path: String
    let program: String
    let logPaths: [String]
    var state: State = .off
    /// The ports it listens on while it runs, its child processes included.
    var ports: [Int] = []

    /// Two files can claim one label, so the file is the identity.
    var id: String { path }
    var isRunning: Bool {
        if case .running = state { return true }
        return false
    }
}

enum BackgroundJobAction: Equatable {
    /// Loads the job. launchd then runs it at once or waits for its schedule.
    case start
    /// Runs a job that is loaded and idle.
    case runNow
    /// Ends the job and unloads it. Its file stays, so it is back at next login.
    case stop
}

enum BackgroundJobsSupport {
    struct Listed: Equatable {
        let pid: Int32?
        let status: Int32
    }

    static let launchctl = "/bin/launchctl"

    private static let interpreters: Set<String> = [
        "sh", "bash", "zsh", "env", "node", "ruby", "perl", "osascript", "python", "python3",
    ]

    static func job(plist data: Data, path: String) -> BackgroundJob? {
        guard let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let label = plist["Label"] as? String, isUsable(label: label) else { return nil }
        let arguments = plist["ProgramArguments"] as? [String] ?? []
        var logPaths: [String] = []
        for key in ["StandardOutPath", "StandardErrorPath"] {
            if let log = plist[key] as? String, log.hasPrefix("/"), log != "/dev/null", !logPaths.contains(log) {
                logPaths.append(log)
            }
        }
        return BackgroundJob(label: label, path: path,
                             program: programName(program: plist["Program"] as? String, arguments: arguments),
                             logPaths: logPaths)
    }

    /// The label becomes part of a launchctl target such as `gui/501/label`,
    /// where a slash would name something else.
    static func isUsable(label: String) -> Bool {
        !label.isEmpty && !label.contains("/")
            && label.rangeOfCharacter(from: .whitespacesAndNewlines.union(.controlCharacters)) == nil
    }

    /// What the job runs, by file name. An interpreter says little about a job,
    /// so its script is named instead.
    static func programName(program: String?, arguments: [String]) -> String {
        guard let executable = program ?? arguments.first else { return "" }
        let name = (executable as NSString).lastPathComponent
        guard interpreters.contains(name),
              let script = arguments.dropFirst().first(where: { $0.hasPrefix("/") }) else { return name }
        return (script as NSString).lastPathComponent
    }

    /// Reads `launchctl list`: a header, then PID, last status and label
    /// separated by tabs, with a dash where there is no process.
    static func parseList(_ text: String) -> [String: Listed] {
        var listed: [String: Listed] = [:]
        for line in text.split(separator: "\n") {
            let fields = line.split(separator: "\t", maxSplits: 2, omittingEmptySubsequences: false)
            guard fields.count == 3, let status = Int32(fields[1]) else { continue }
            listed[String(fields[2])] = Listed(pid: Int32(fields[0]), status: status)
        }
        return listed
    }

    static func state(of listed: Listed?) -> BackgroundJob.State {
        guard let listed else { return .off }
        if let pid = listed.pid { return .running(pid: pid) }
        return listed.status == 0 ? .waiting : .failed(status: listed.status)
    }

    static func ports(of pid: Int32, listening: [Int32: Set<Int>], parents: [(pid: pid_t, ppid: pid_t)]) -> [Int] {
        let family = [pid] + KillProcessSupport.descendants(of: pid, parents: parents)
        return LocalProjectsSupport.stablePorts(family.reduce(into: []) { $0.formUnion(listening[$1] ?? []) })
    }

    /// Running jobs first, then by label.
    static func comesBefore(_ lhs: BackgroundJob, _ rhs: BackgroundJob) -> Bool {
        if lhs.isRunning != rhs.isRunning { return lhs.isRunning }
        return lhs.label.localizedStandardCompare(rhs.label) == .orderedAscending
    }

    static func arguments(for action: BackgroundJobAction, job: BackgroundJob, uid: uid_t) -> [String] {
        switch action {
        case .start: return ["bootstrap", "gui/\(uid)", job.path]
        case .runNow: return ["kickstart", "gui/\(uid)/\(job.label)"]
        case .stop: return ["bootout", "gui/\(uid)/\(job.label)"]
        }
    }

    /// launchctl can report success before launchd is done, and an error for a
    /// job that did reach the wanted state, so the list has the last word.
    static func reached(_ action: BackgroundJobAction, status: Int32, listed: Listed?) -> Bool {
        switch action {
        case .start: return listed != nil
        case .runNow: return status == 0
        case .stop: return listed == nil
        }
    }

    /// The error log explains a failure best; otherwise the output comes first.
    static func logPath(for job: BackgroundJob, exists: (String) -> Bool) -> String? {
        var paths = job.logPaths
        if case .failed = job.state { paths.reverse() }
        return paths.first(where: exists)
    }
}
