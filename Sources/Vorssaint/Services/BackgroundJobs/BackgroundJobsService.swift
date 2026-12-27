// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import Darwin
import Foundation

/// Lists and controls the launchd jobs in `~/Library/LaunchAgents`. It reads on
/// demand only, changes no file and never asks for administrator rights.
final class BackgroundJobsService: ObservableObject {
    static let shared = BackgroundJobsService()

    @Published private(set) var jobs: [BackgroundJob] = []
    @Published private(set) var isRefreshing = false
    @Published private(set) var hasLoadedOnce = false
    @Published private(set) var refreshFailed = false
    /// Jobs with an action under way, by identity.
    @Published private(set) var busy: Set<String> = []
    /// The label of the last job that did not do what was asked.
    @Published private(set) var failedLabel: String?

    private static let folder = URL(fileURLWithPath: NSHomeDirectory())
        .appendingPathComponent("Library/LaunchAgents", isDirectory: true)

    func refresh() {
        guard !isRefreshing else { return }
        isRefreshing = true
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Self.snapshot()
            DispatchQueue.main.async {
                if let result {
                    self.jobs = result
                    self.hasLoadedOnce = true
                }
                self.refreshFailed = result == nil
                self.isRefreshing = false
            }
        }
    }

    func perform(_ action: BackgroundJobAction, on job: BackgroundJob) {
        guard AppFeature.backgroundJobs.isAvailable, busy.insert(job.id).inserted else { return }
        failedLabel = nil
        DispatchQueue.global(qos: .userInitiated).async {
            let ok = Self.run(action, on: job)
            let result = Self.snapshot()
            DispatchQueue.main.async {
                self.busy.remove(job.id)
                if !ok { self.failedLabel = job.label }
                if let result { self.jobs = result }
            }
        }
    }

    private static func run(_ action: BackgroundJobAction, on job: BackgroundJob) -> Bool {
        // launchd gives a job 20 seconds to end by itself before it is killed.
        let status = Shell.run(BackgroundJobsSupport.launchctl,
                               BackgroundJobsSupport.arguments(for: action, job: job, uid: getuid()),
                               timeout: 30).status
        for attempt in 0..<20 {
            if attempt > 0 { Thread.sleep(forTimeInterval: 0.25) }
            guard let listed = list() else { continue }
            if BackgroundJobsSupport.reached(action, status: status, listed: listed[job.label]) { return true }
            // Only a stop can still be under way once launchctl has answered.
            if action != .stop { return false }
        }
        return false
    }

    private static func list() -> [String: BackgroundJobsSupport.Listed]? {
        let result = Shell.run(BackgroundJobsSupport.launchctl, ["list"])
        return result.status == 0 ? BackgroundJobsSupport.parseList(result.output) : nil
    }

    private static func snapshot() -> [BackgroundJob]? {
        guard let listed = list() else { return nil }
        // No folder means no jobs, which is how a new Mac starts.
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        // A job still shows when its ports cannot be read.
        let listening = LocalProcessReader.listening() ?? [:]
        let parents = LocalProcessReader.parents()
        return files.filter { $0.pathExtension == "plist" }.compactMap { file -> BackgroundJob? in
            guard let data = try? Data(contentsOf: file),
                  var job = BackgroundJobsSupport.job(plist: data, path: file.path) else { return nil }
            job.state = BackgroundJobsSupport.state(of: listed[job.label])
            if case .running(let pid) = job.state {
                job.ports = BackgroundJobsSupport.ports(of: pid, listening: listening, parents: parents)
            }
            return job
        }
        .sorted(by: BackgroundJobsSupport.comesBefore)
    }
}
