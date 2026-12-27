// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import Foundation

/// The containers of one Compose project, or one container on its own.
struct ContainerStack: Equatable, Identifiable {
    /// A port of this Mac that leads into a container.
    struct Page: Equatable {
        let container: String
        let port: Int
    }

    let name: String
    let isCompose: Bool
    let containerIDs: [String]
    let runningCount: Int
    let pages: [Page]
    var isRunning: Bool { runningCount > 0 }
    var id: String { isCompose ? "compose/\(name)" : "container/\(name)" }
}

enum ContainerStacksSupport {
    static let listArguments = ["ps", "-a", "--no-trunc", "--format",
                                "{{.ID}}\t{{.State}}\t{{.Names}}\t{{.Label \"com.docker.compose.project\"}}\t{{.Ports}}"]
    /// Ports of databases, caches and mail servers, which answer no browser.
    private static let otherServices: Set<Int> = [25, 1025, 1433, 1521, 2525, 3306, 5432, 5672, 6379, 9092, 11211, 27017]
    /// Addresses that `localhost` reaches.
    private static let localHosts: Set<String> = ["0.0.0.0", "127.0.0.1", "::", "[::]", "[::1]"]

    static func dockerPaths(home: String) -> [String] {
        ["/usr/local/bin/docker", "/opt/homebrew/bin/docker", home + "/.docker/bin/docker",
         home + "/.orbstack/bin/docker", "/Applications/Docker.app/Contents/Resources/bin/docker"]
    }

    /// Running stacks first, then by name.
    static func parse(_ text: String) -> [ContainerStack] {
        struct Group { var isCompose: Bool; var ids: [String]; var running: Int; var pages: [ContainerStack.Page] }
        var groups: [String: Group] = [:]
        for line in text.split(separator: "\n") {
            let fields = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
            guard fields.count == 5, fields[0].count >= 12, fields[0].allSatisfy(\.isHexDigit),
                  !fields[2].isEmpty else { continue }
            let isCompose = !fields[3].isEmpty
            let key = isCompose ? "compose/\(fields[3])" : "container/\(fields[2])"
            var group = groups[key] ?? Group(isCompose: isCompose, ids: [], running: 0, pages: [])
            group.ids.append(fields[0])
            if ["running", "restarting", "paused"].contains(fields[1]) { group.running += 1 }
            group.pages += ports(fields[4]).map { .init(container: fields[2], port: $0) }
            groups[key] = group
        }
        return groups.map { key, group in
            ContainerStack(name: String(key.drop { $0 != "/" }.dropFirst()), isCompose: group.isCompose,
                           containerIDs: group.ids, runningCount: group.running,
                           pages: group.pages.sorted { $0.port < $1.port })
        }
        .sorted {
            if $0.isRunning != $1.isRunning { return $0.isRunning }
            return $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
    }

    /// Reads published ports such as `0.0.0.0:8080->80/tcp, [::]:8080->80/tcp`.
    /// Docker writes neighbouring ports as one range.
    static func ports(_ text: String) -> [Int] {
        func range(_ text: Substring) -> ClosedRange<Int>? {
            let ends = text.split(separator: "-").map { Int($0) ?? 0 }
            guard let first = ends.first, let last = ends.last, ends.count <= 2,
                  first > 0, first <= last, last <= 65535 else { return nil }
            return first...last
        }
        var found: Set<Int> = []
        for entry in text.components(separatedBy: ", ") where entry.hasSuffix("/tcp") {
            let sides = entry.dropLast(4).components(separatedBy: "->")
            guard sides.count == 2, let colon = sides[0].lastIndex(of: ":"),
                  localHosts.contains(String(sides[0][..<colon])),
                  let outside = range(sides[0][sides[0].index(after: colon)...]),
                  let inside = range(sides[1][...]), outside.count == inside.count else { continue }
            found.formUnion(zip(outside, inside).filter { !otherServices.contains($1) }.map(\.0))
        }
        return found.sorted()
    }

    /// A container on its own that has ended is most often a leftover of one
    /// `docker run`, so it shows only when it was seen running before.
    static func visible(_ stacks: [ContainerStack], seen: Set<String>) -> [ContainerStack] {
        stacks.filter { $0.isCompose || $0.isRunning || seen.contains($0.id) }
    }
}
