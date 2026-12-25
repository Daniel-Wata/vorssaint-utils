// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import AppKit

/// Lists Docker containers by Compose project and starts or stops them. It
/// removes nothing and reads on demand only.
final class ContainerStacksService: ObservableObject {
    static let shared = ContainerStacksService()

    enum State: Equatable {
        case unknown
        /// No docker command on this Mac.
        case missing
        /// The command exists and its engine does not answer.
        case off
        case ready
    }

    @Published private(set) var state: State = .unknown
    @Published private(set) var stacks: [ContainerStack] = []
    /// Stacks with an action under way, by identity.
    @Published private(set) var busy: Set<String> = []
    @Published private(set) var isStartingEngine = false
    /// The name of the last stack that did not do what was asked.
    @Published private(set) var failedName: String?

    private var isRefreshing = false
    private var seen: Set<String> = []

    /// The app that runs the engine, when there is one to open.
    var engineApp: URL? {
        ["com.docker.docker", "dev.kdrag0n.MacVirt"].lazy
            .compactMap { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) }.first
    }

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

    func setRunning(_ running: Bool, _ stack: ContainerStack) {
        guard AppFeature.backgroundJobs.isAvailable, busy.insert(stack.id).inserted else { return }
        failedName = nil
        DispatchQueue.global(qos: .userInitiated).async {
            if let docker = Self.docker {
                // Docker gives each container ten seconds to end by itself.
                Shell.run(docker, [running ? "start" : "stop"] + stack.containerIDs, timeout: 120)
            }
            let result = Self.snapshot()
            DispatchQueue.main.async {
                self.busy.remove(stack.id)
                self.publish(result)
                let now = result.stacks.first { $0.id == stack.id }
                if result.state != .ready || now?.isRunning != running { self.failedName = stack.name }
            }
        }
    }

    func startEngine() {
        guard !isStartingEngine, let app = engineApp else { return }
        isStartingEngine = true
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = false
        NSWorkspace.shared.openApplication(at: app, configuration: configuration)
        DispatchQueue.global(qos: .userInitiated).async {
            var result = Self.snapshot()
            let deadline = Date().addingTimeInterval(90)
            while result.state == .off, Date() < deadline {
                Thread.sleep(forTimeInterval: 2)
                result = Self.snapshot()
            }
            DispatchQueue.main.async {
                self.isStartingEngine = false
                self.publish(result)
            }
        }
    }

    private func publish(_ result: (state: State, stacks: [ContainerStack])) {
        state = result.state
        seen.formUnion(result.stacks.filter(\.isRunning).map(\.id))
        stacks = ContainerStacksSupport.visible(result.stacks, seen: seen)
    }

    private static var docker: String? {
        ContainerStacksSupport.dockerPaths(home: NSHomeDirectory())
            .first(where: FileManager.default.isExecutableFile(atPath:))
    }

    private static func snapshot() -> (state: State, stacks: [ContainerStack]) {
        guard let docker else { return (.missing, []) }
        let result = Shell.run(docker, ContainerStacksSupport.listArguments, timeout: 10)
        return result.status == 0 ? (.ready, ContainerStacksSupport.parse(result.output)) : (.off, [])
    }
}
