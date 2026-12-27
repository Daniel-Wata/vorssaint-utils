// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import AppKit
import SwiftUI

/// The background jobs list, shared by the Settings page and the menu bar panel
/// so both look and behave the same. `compact` shrinks it for the panel.
struct BackgroundJobsListView: View {
    @ObservedObject private var l10n = L10n.shared
    @ObservedObject private var jobs = BackgroundJobsService.shared
    @ObservedObject private var projects = LocalProjectsService.shared
    @ObservedObject private var containers = ContainerStacksService.shared
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.notchPresentation) private var inNotch
    @State private var pending: PendingStop?
    var compact = false

    private struct PendingStop {
        let name: String
        let message: String
        let perform: () -> Void
    }

    private var strings: BackgroundJobsFeatureStrings { FeatureStrings.backgroundJobs(l10n.language) }
    private var moreOptions: String { FeatureStrings.mouseClickDebounce(l10n.language).moreOptions }

    static func refresh() {
        BackgroundJobsService.shared.refresh()
        LocalProjectsService.shared.refresh()
        ContainerStacksService.shared.refresh()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: compact ? 10 : 0) {
            ForEach(notices, id: \.self, content: notice)
            if isLoading {
                loadingState
            } else if isEmpty {
                // After a failed read the notice above already says why.
                if notices.isEmpty { emptyState } else if !compact { Spacer() }
            } else if compact {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 6) { sections }
                }
                .frame(maxHeight: 260)
            } else {
                List { sections.listRowSeparator(.hidden) }
                    .listStyle(.inset)
            }
        }
        .alert(pending.map { String(format: strings.stopFormat, $0.name) } ?? "",
               isPresented: Binding(get: { pending != nil }, set: { if !$0 { pending = nil } })) {
            Button(l10n.s.uninstallerCancel, role: .cancel) { pending = nil }
            Button(strings.stop, role: .destructive) {
                pending?.perform()
                pending = nil
            }
        } message: {
            Text(pending?.message ?? "")
        }
    }

    // MARK: - States

    /// The sections arrive together: one that came later would move a row away
    /// from under the pointer. A list that could not be read is not waited for.
    private var isLoading: Bool {
        !(jobs.hasLoadedOnce || jobs.refreshFailed)
            || !(projects.hasLoadedOnce || projects.refreshFailed)
            || containers.state == .unknown
    }

    private var showsContainers: Bool { containers.state == .off || !containers.stacks.isEmpty }
    private var isEmpty: Bool { jobs.jobs.isEmpty && projects.rows.isEmpty && !showsContainers }

    private var notices: [String] {
        let failed = [projects.failedName, containers.failedName, jobs.failedLabel].compactMap { $0 }
        return (jobs.refreshFailed || projects.refreshFailed ? [strings.loadFailed] : [])
            + failed.map { String(format: strings.actionFailedFormat, $0) }
    }

    @ViewBuilder
    private func notice(_ text: String) -> some View {
        let label = Label(text, systemImage: "exclamationmark.triangle")
            .font(compact ? .system(size: 10.5) : .callout).foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
        if compact { label.panelCard() } else { label.padding(14) }
    }

    @ViewBuilder
    private var emptyState: some View {
        let content = VStack(spacing: compact ? 4 : 8) {
            Image(systemName: AppFeature.backgroundJobs.symbolName)
                .font(.system(size: compact ? 16 : 25)).foregroundStyle(.tertiary)
            Text(strings.projectsEmpty)
                .font(compact ? .system(size: 10.5, weight: .medium) : .callout).foregroundStyle(.secondary)
            Text(strings.empty)
                .font(compact ? .system(size: 9.5) : .caption).foregroundStyle(.tertiary)
        }
        .multilineTextAlignment(.center)
        placed(content)
    }

    private var loadingState: some View { placed(ProgressView().controlSize(.small)) }

    @ViewBuilder
    private func placed(_ content: some View) -> some View {
        if compact {
            content.frame(maxWidth: .infinity).frame(minHeight: 72).panelCard()
        } else {
            content.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    // MARK: - Sections

    @ViewBuilder
    private var sections: some View {
        if !projects.rows.isEmpty {
            Section { ForEach(projects.rows, content: projectRow) } header: { header(strings.projectsSection) }
        }
        if showsContainers {
            Section {
                if containers.state == .off { engineRow }
                ForEach(containers.stacks, content: stackRow)
            } header: { header("Docker") }
        }
        if !jobs.jobs.isEmpty {
            Section { ForEach(jobs.jobs, content: jobRow) } header: { header(strings.loginSection) }
        }
    }

    @ViewBuilder
    private func header(_ title: String) -> some View {
        if compact {
            sectionTitle(title).padding(.top, 4).accessibilityAddTraits(.isHeader)
        } else {
            Text(title)
        }
    }

    // MARK: - Rows

    private func projectRow(_ row: LocalProjectRow) -> some View {
        let ports = row.project.ports.map { ":\($0)" }.joined(separator: " ")
        return self.row(symbol: "folder", tint: row.isRunning ? running : .secondary, title: row.name,
                        detail: "\(row.isRunning ? strings.running : strings.off)  •  \(ports)",
                        help: row.project.folder, isBusy: projects.busy.contains(row.id)) {
            Button {
                row.isPinned ? projects.unpin(row) : projects.pin(row)
            } label: {
                Image(systemName: row.isPinned ? "pin.fill" : "pin")
            }
            .help(pinTitle(row))
            .accessibilityLabel("\(pinTitle(row)): \(row.name)")
            if row.isRunning {
                openButton(row.name, row.project.ports.map { ($0, ":\($0)") })
                stopButton(row.name, message: row.isPinned ? strings.stopPinnedMessage : strings.stopUnpinnedMessage) {
                    projects.stop(row)
                }
            } else {
                startButton(row.name) { projects.start(row) }
            }
        } menu: {
            logButton(existing(LocalProjectsService.logPath(for: row.project.folder)))
            finderButton(row.project.folder)
        }
    }

    private func stackRow(_ stack: ContainerStack) -> some View {
        let count = String(format: strings.containersFormat, stack.runningCount, stack.containerIDs.count)
        return row(symbol: "square.stack.3d.up", tint: stack.isRunning ? running : .secondary, title: stack.name,
                   detail: stack.isRunning ? (stack.isCompose ? count : strings.running) : strings.off,
                   help: stack.name, isBusy: containers.busy.contains(stack.id)) {
            if stack.isRunning {
                openButton(stack.name, stack.pages.map { ($0.port, "\($0.container)  :\($0.port)") })
                stopButton(stack.name, message: strings.stopContainersMessage) { containers.setRunning(false, stack) }
            } else {
                startButton(stack.name) { containers.setRunning(true, stack) }
            }
        }
    }

    private var engineRow: some View {
        row(symbol: "square.stack.3d.up", tint: .secondary, title: strings.dockerOff, detail: strings.off,
            help: strings.dockerOff, isBusy: containers.isStartingEngine) {
            if containers.engineApp != nil {
                Button(strings.startDocker) { containers.startEngine() }
            }
        }
    }

    private func jobRow(_ job: BackgroundJob) -> some View {
        let ports = job.ports.map { ":\($0)" }.joined(separator: " ")
        let detail = [stateText(job.state), job.program, ports].filter { !$0.isEmpty }.joined(separator: "  •  ")
        return row(symbol: "gearshape", tint: tint(job.state), title: job.label,
                   detail: detail, help: job.label, isBusy: jobs.busy.contains(job.id)) {
            openButton(job.label, job.ports.map { ($0, ":\($0)") })
            if job.state == .off {
                startButton(job.label) { jobs.perform(.start, on: job) }
            } else {
                stopButton(job.label, message: strings.stopMessage) { jobs.perform(.stop, on: job) }
            }
        } menu: {
            if job.state != .off, !job.isRunning {
                Button(strings.runNow) { jobs.perform(.runNow, on: job) }
                Divider()
            }
            logButton(BackgroundJobsSupport.logPath(for: job, exists: FileManager.default.fileExists(atPath:)))
            finderButton(job.path)
        }
    }

    private func row(symbol: String, tint: Color, title: String, detail: String, help: String, isBusy: Bool,
                     @ViewBuilder actions: () -> some View) -> some View {
        rowContent(symbol: symbol, tint: tint, title: title, detail: detail, help: help) {
            if isBusy { ProgressView().controlSize(.mini) } else { actions() }
        }
    }

    /// The context menu alone is easy to miss, so its actions also have a button.
    private func row(symbol: String, tint: Color, title: String, detail: String, help: String, isBusy: Bool,
                     @ViewBuilder actions: () -> some View, @ViewBuilder menu: () -> some View) -> some View {
        let items = menu()
        return rowContent(symbol: symbol, tint: tint, title: title, detail: detail, help: help) {
            if isBusy { ProgressView().controlSize(.mini) } else { actions() }
            Menu { items } label: { Image(systemName: "ellipsis.circle") }
                .menuStyle(.borderlessButton)
                // The borderless popup ignores the label's foreground style.
                .tint(.secondary)
                .menuIndicator(.hidden)
                .fixedSize()
                .help(moreOptions)
                .accessibilityLabel("\(moreOptions): \(title)")
        }
        .contextMenu { items }
    }

    private func rowContent(symbol: String, tint: Color, title: String, detail: String, help: String,
                            @ViewBuilder trailing: () -> some View) -> some View {
        HStack(spacing: 8) {
            Image(systemName: symbol)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(tint)
                .frame(width: 18)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(.system(size: compact ? 11.5 : 12, weight: .semibold))
                    .lineLimit(1).truncationMode(.middle)
                Text(detail)
                    .font(.system(size: compact ? 9.5 : 10.5)).foregroundStyle(.secondary)
                    .lineLimit(1).truncationMode(.middle)
            }
            .help(help)
            Spacer(minLength: 4)
            HStack(spacing: 4) { trailing() }
                .buttonStyle(.bordered).controlSize(.mini)
                // A long name gives way before a button does.
                .fixedSize()
        }
        .padding(.vertical, compact ? 4 : 3)
        .padding(.horizontal, compact ? 6 : 0)
        .background(Color.primary.opacity(compact ? 0.03 : 0), in: RoundedRectangle(cornerRadius: 6))
        .contentShape(Rectangle())
    }

    // MARK: - Texts and colors

    private var running: Color { PanelMetricColor.green(for: colorScheme) }

    private func tint(_ state: BackgroundJob.State) -> Color {
        switch state {
        case .running: return running
        case .waiting: return .accentColor
        case .failed: return PanelMetricColor.orange(for: colorScheme)
        case .off: return .secondary
        }
    }

    private func stateText(_ state: BackgroundJob.State) -> String {
        switch state {
        case .running: return strings.running
        case .waiting: return strings.waiting
        case .failed(let status): return String(format: strings.failedFormat, status)
        case .off: return strings.off
        }
    }

    private func pinTitle(_ row: LocalProjectRow) -> String {
        row.isPinned ? FeatureStrings.clipboard(l10n.language).unpin : strings.pin
    }

    // MARK: - Actions

    /// Opens the page of the only port, or asks which one.
    @ViewBuilder
    private func openButton(_ name: String, _ pages: [(port: Int, title: String)]) -> some View {
        let title = FeatureStrings.commandBar(l10n.language).openInBrowser
        let icon = Image(systemName: "arrow.up.forward.app")
        if pages.count == 1 {
            Button { open(pages[0].port) } label: { icon }
                .help(title)
                .accessibilityLabel("\(title): \(name)")
        } else if !pages.isEmpty {
            Menu {
                ForEach(pages, id: \.port) { page in
                    Button(page.title) { open(page.port) }
                }
            } label: { icon }
                .menuStyle(.button)
                .menuIndicator(.hidden)
                .fixedSize()
                .help(title)
                .accessibilityLabel("\(title): \(name)")
        }
    }

    private func startButton(_ name: String, action: @escaping () -> Void) -> some View {
        Button(strings.start, action: action).accessibilityLabel("\(strings.start): \(name)")
    }

    private func stopButton(_ name: String, message: String, action: @escaping () -> Void) -> some View {
        Button(strings.stop) { confirm(PendingStop(name: name, message: message, perform: action)) }
            .accessibilityLabel("\(strings.stop): \(name)")
    }

    /// The alert would hang from the island as a sheet; there it asks on its own.
    private func confirm(_ stop: PendingStop) {
        guard inNotch else {
            pending = stop
            return
        }
        DispatchQueue.main.async {
            guard NSAlert.confirmAboveIsland(String(format: strings.stopFormat, stop.name),
                                             message: stop.message, action: strings.stop, destructive: true,
                                             cancel: l10n.s.uninstallerCancel) else { return }
            stop.perform()
        }
    }

    private func open(_ port: Int) {
        guard let url = LocalProjectsSupport.pageURL(port: port), NSWorkspace.shared.open(url) else {
            NSSound.beep()
            return
        }
    }

    @ViewBuilder
    private func logButton(_ path: String?) -> some View {
        if let path { Button(strings.showLog) { openLog(path) } }
    }

    private func finderButton(_ path: String) -> some View {
        Button(FeatureStrings.commandBar(l10n.language).actionRevealInFinder) {
            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
        }
    }

    private func existing(_ path: String) -> String? {
        FileManager.default.fileExists(atPath: path) ? path : nil
    }

    /// Console follows a log as it grows, whatever its file extension.
    private func openLog(_ path: String) {
        let file = URL(fileURLWithPath: path)
        guard let console = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Console") else {
            NSWorkspace.shared.activateFileViewerSelecting([file])
            return
        }
        NSWorkspace.shared.open([file], withApplicationAt: console,
                                configuration: NSWorkspace.OpenConfiguration())
    }
}
