// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import Foundation

/// The containers of one Compose project, or one container on its own.
struct ContainerStack: Equatable, Identifiable {
    let name: String
    let isCompose: Bool
    let containerIDs: [String]
    let runningCount: Int
    var isRunning: Bool { runningCount > 0 }
    var id: String { isCompose ? "compose/\(name)" : "container/\(name)" }
}

enum ContainerStacksSupport {
    static let listArguments = ["ps", "-a", "--no-trunc", "--format",
                                "{{.ID}}\t{{.State}}\t{{.Names}}\t{{.Label \"com.docker.compose.project\"}}"]

    static func dockerPaths(home: String) -> [String] {
        ["/usr/local/bin/docker", "/opt/homebrew/bin/docker", home + "/.docker/bin/docker",
         home + "/.orbstack/bin/docker", "/Applications/Docker.app/Contents/Resources/bin/docker"]
    }

    /// Running stacks first, then by name.
    static func parse(_ text: String) -> [ContainerStack] {
        struct Group { var isCompose: Bool; var ids: [String]; var running: Int }
        var groups: [String: Group] = [:]
        for line in text.split(separator: "\n") {
            let fields = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
            guard fields.count == 4, fields[0].count >= 12, fields[0].allSatisfy(\.isHexDigit),
                  !fields[2].isEmpty else { continue }
            let isCompose = !fields[3].isEmpty
            let key = isCompose ? "compose/\(fields[3])" : "container/\(fields[2])"
            var group = groups[key] ?? Group(isCompose: isCompose, ids: [], running: 0)
            group.ids.append(fields[0])
            if ["running", "restarting", "paused"].contains(fields[1]) { group.running += 1 }
            groups[key] = group
        }
        return groups.map { key, group in
            ContainerStack(name: String(key.drop { $0 != "/" }.dropFirst()), isCompose: group.isCompose,
                           containerIDs: group.ids, runningCount: group.running)
        }
        .sorted {
            if $0.isRunning != $1.isRunning { return $0.isRunning }
            return $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
    }

    /// A container on its own that has ended is most often a leftover of one
    /// `docker run`, so it shows only when it was seen running before.
    static func visible(_ stacks: [ContainerStack], seen: Set<String>) -> [ContainerStack] {
        stacks.filter { $0.isCompose || $0.isRunning || seen.contains($0.id) }
    }
}
