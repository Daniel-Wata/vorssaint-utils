// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import Darwin
import Foundation

/// Finds the projects that were started by hand, ends them, and starts the
/// pinned ones again. It reads on demand only.
final class LocalProjectsService: ObservableObject {
    static let shared = LocalProjectsService()

    @Published private(set) var rows: [LocalProjectRow] = []
    @Published private(set) var hasLoadedOnce = false
    @Published private(set) var refreshFailed = false
    /// Projects with an action under way, by folder.
    @Published private(set) var busy: Set<String> = []
    /// The name of the last project that did not do what was asked.
    @Published private(set) var failedName: String?

    private var running: [LocalProject] = []
    private var isRefreshing = false

    private static let logFolder = NSHomeDirectory() + "/Library/Logs/Vorssaint/Projects"

    /// The kernel names folders by their real path, so the home folder has to be
    /// compared by that one too.
    private static let home: String = {
        guard let path = realpath(NSHomeDirectory(), nil) else { return NSHomeDirectory() }
        defer { free(path) }
        return String(cString: path)
    }()

    func refresh() {
        guard !isRefreshing else { return }
        isRefreshing = true
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Self.snapshot()
            DispatchQueue.main.async {
                self.isRefreshing = false
                self.publish(result)
            }
        }
    }

    // MARK: Pins

    /// Remembers how the project runs now, so it can be started again.
    func pin(_ row: LocalProjectRow) {
        guard let project = running.first(where: { $0.folder == row.id }) else { return }
        pinned = pinned.filter { $0.folder != row.id } + [project]
    }

    func unpin(_ row: LocalProjectRow) {
        pinned = pinned.filter { $0.folder != row.id }
    }

    /// Arguments can hold private values, so this key stays out of backups.
    private var pinned: [LocalProject] {
        get {
            UserDefaults.standard.data(forKey: DefaultsKey.backgroundJobsPinnedProjects)
                .flatMap { try? JSONDecoder().decode([LocalProject].self, from: $0) } ?? []
        }
        set {
            UserDefaults.standard.set(try? JSONEncoder().encode(newValue),
                                      forKey: DefaultsKey.backgroundJobsPinnedProjects)
            updateRows()
        }
    }

    // MARK: Actions

    func start(_ row: LocalProjectRow) {
        guard let project = pinned.first(where: { $0.folder == row.id }) else { return }
        perform(on: row) { Self.start(project) }
    }

    func stop(_ row: LocalProjectRow) {
        perform(on: row) { Self.stop(folder: row.id) }
    }

    static func logPath(for folder: String) -> String {
        "\(logFolder)/\(LocalProjectsSupport.logName(for: folder))"
    }

    private func perform(on row: LocalProjectRow, _ action: @escaping () -> Bool) {
        guard AppFeature.backgroundJobs.isAvailable, busy.insert(row.id).inserted else { return }
        failedName = nil
        DispatchQueue.global(qos: .userInitiated).async {
            let ok = action()
            let result = Self.snapshot()
            DispatchQueue.main.async {
                self.busy.remove(row.id)
                if !ok { self.failedName = row.name }
                self.publish(result)
            }
        }
    }

    private func publish(_ result: [LocalProjectsSupport.Running]?) {
        refreshFailed = result == nil
        guard let result else { return }
        running = result.map(\.project)
        hasLoadedOnce = true
        updateRows()
    }

    private func updateRows() {
        rows = LocalProjectsSupport.rows(running: running, pinned: pinned)
    }

    private static func start(_ project: LocalProject) -> Bool {
        let log = logPath(for: project.folder)
        let files = FileManager.default
        try? files.createDirectory(atPath: logFolder, withIntermediateDirectories: true)
        // Each start begins a new log, which only its owner can read.
        guard files.createFile(atPath: log, contents: nil, attributes: [.posixPermissions: 0o600]) else { return false }
        var started: [Int32] = []
        for command in project.commands {
            let result = BoundedProcessRunner.runInNewSession(
                "/bin/zsh", LocalProjectsSupport.launchArguments(for: command, log: log),
                timeout: 20, maxOutputBytes: 64 * 1024)
            guard let pid = LocalProjectsSupport.launchedPid(in: String(decoding: result.output, as: UTF8.self))
            else { continue }
            started.append(pid)
        }
        guard started.count == project.commands.count else { return false }
        // A first build can take a while before the port opens.
        let deadline = Date().addingTimeInterval(45)
        var isRunning = false
        var firstEnd: Date?
        while Date() < deadline {
            Thread.sleep(forTimeInterval: 0.7)
            if let now = snapshot()?.first(where: { $0.project.folder == project.folder }) {
                isRunning = true
                if Set(project.ports).isSubset(of: now.project.ports) { return true }
            } else {
                isRunning = false
            }
            // A command that ended while its port is still missing has failed. It
            // gets a moment, since some hand their work to another process.
            if started.contains(where: { LocalProcessReader.startTime(of: $0) == nil }) {
                let end = firstEnd ?? Date()
                firstEnd = end
                if Date().timeIntervalSince(end) > 3 { return false }
            }
        }
        // Another port is fine: a tool takes the next one when its own is taken.
        return isRunning
    }

    private static func stop(folder: String) -> Bool {
        guard let result = snapshot() else { return false }
        guard let project = result.first(where: { $0.project.folder == folder }) else { return true }
        let parents = LocalProcessReader.parents()
        var pids = project.roots
        for root in project.roots {
            pids += KillProcessSupport.descendants(of: root, parents: parents).filter { !pids.contains($0) }
        }
        // The start time tells a process from a later one with the same number.
        let targets = pids.filter { !KillProcessSupport.isProtected(pid: $0) }
            .compactMap { pid in LocalProcessReader.startTime(of: pid).map { (pid: pid, startedAt: $0) } }
        func alive() -> [Int32] {
            targets.filter { LocalProcessReader.startTime(of: $0.pid) == $0.startedAt }.map(\.pid)
        }
        // Parents first, so none of them replaces a child that ends.
        for pid in alive() { kill(pid, SIGTERM) }
        for _ in 0..<40 {
            if alive().isEmpty { break }
            Thread.sleep(forTimeInterval: 0.25)
        }
        guard alive().isEmpty, let after = snapshot() else { return false }
        return !after.contains { $0.project.folder == folder }
    }

    private static func snapshot() -> [LocalProjectsSupport.Running]? {
        let list = Shell.run(BackgroundJobsSupport.launchctl, ["list"])
        guard list.status == 0 else { return nil }
        guard let listening = LocalProcessReader.listening() else { return nil }
        // Opened apps are in the list too, under a name of their own.
        let jobs = BackgroundJobsSupport.parseList(list.output)
            .filter { !$0.key.hasPrefix("application.") }.compactMap(\.value.pid)
        return LocalProjectsSupport.running(listening: listening, jobs: Set(jobs), home: home,
                                            process: LocalProcessReader.process(_:))
    }
}

/// Reads processes of the user from the kernel. It opens none of their files,
/// so a project in a protected folder brings up no permission prompt.
enum LocalProcessReader {
    static func startTime(of pid: Int32) -> UInt64? {
        info(of: pid).map { $0.pbi_start_tvsec &* 1_000_000 &+ $0.pbi_start_tvusec }
    }

    static func parents() -> [(pid: pid_t, ppid: pid_t)] {
        var pids = [pid_t](repeating: 0, count: Int(proc_listallpids(nil, 0)) + 256)
        let count = proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.stride))
        return pids.prefix(max(0, Int(count))).compactMap { pid in
            info(of: pid).map { (pid, pid_t($0.pbi_ppid)) }
        }
    }

    /// The TCP ports each process listens on.
    static func listening() -> [Int32: Set<Int>]? {
        // lsof reports an error when nothing listens at all.
        let sockets = Shell.run("/usr/sbin/lsof", ["-nP", "+c0", "-iTCP", "-sTCP:LISTEN", "-F", "pcnPT"])
        guard sockets.status == 0 || sockets.status == 1 else { return nil }
        var ports: [Int32: Set<Int>] = [:]
        for entry in PortManagerSupport.parseLsof(sockets.output) {
            ports[entry.pid, default: []].insert(entry.port)
        }
        return ports
    }

    static func process(_ pid: Int32) -> LocalProcess? {
        guard let info = info(of: pid), info.pbi_uid == getuid() else { return nil }
        var folders = proc_vnodepathinfo()
        let size = Int32(MemoryLayout<proc_vnodepathinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &folders, size) == size else { return nil }
        let folder = withUnsafeBytes(of: folders.pvi_cdir.vip_path) {
            String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self)
        }
        var path = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)
        guard proc_pidpath(pid, &path, UInt32(path.count)) > 0,
              let parsed = arguments(of: pid).flatMap(LocalProjectsSupport.parseArguments) else { return nil }
        return LocalProcess(pid: pid, parent: Int32(info.pbi_ppid), folder: folder,
                            executable: String(cString: path), arguments: parsed.arguments,
                            environment: parsed.environment)
    }

    private static func info(of pid: Int32) -> proc_bsdinfo? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
        return info
    }

    private static func arguments(of pid: Int32) -> [UInt8]? {
        var name = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        guard sysctl(&name, 3, nil, &size, nil, 0) == 0, size > 0 else { return nil }
        var bytes = [UInt8](repeating: 0, count: size)
        guard sysctl(&name, 3, &bytes, &size, nil, 0) == 0 else { return nil }
        return Array(bytes.prefix(size))
    }
}
