// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import SwiftUI

struct PanelBackgroundJobsView: View {
    @ObservedObject private var l10n = L10n.shared
    @ObservedObject private var jobs = BackgroundJobsService.shared
    @ObservedObject private var projects = LocalProjectsService.shared
    @ObservedObject private var containers = ContainerStacksService.shared

    var onClose: () -> Void

    private var strings: BackgroundJobsFeatureStrings { FeatureStrings.backgroundJobs(l10n.language) }
    private var refreshTitle: String { FeatureStrings.portManager(l10n.language).refresh }
    private var runningCount: Int {
        jobs.jobs.filter(\.isRunning).count + projects.rows.filter(\.isRunning).count
            + containers.stacks.filter(\.isRunning).count
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            header
            controls
            BackgroundJobsListView(compact: true)
        }
        .onAppear {
            PanelInteractionState.shared.viewKeepsPopoverOpen = true
            BackgroundJobsListView.refresh()
        }
        .onDisappear { PanelInteractionState.shared.viewKeepsPopoverOpen = false }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var header: some View {
        HStack(spacing: 8) {
            Label(strings.title, systemImage: AppFeature.backgroundJobs.symbolName)
                .font(.system(size: 12, weight: .semibold))
            Spacer()
            Button {
                SettingsRouter.shared.page = .backgroundJobs
                appDelegate()?.openSettingsWindow()
            } label: {
                Image(systemName: "gearshape")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .frame(width: 22, height: 22)
            }
            .buttonStyle(.plain)
            .help(l10n.s.menuSettings)
            .accessibilityLabel(l10n.s.menuSettings)
            Button(action: onClose) {
                Image(systemName: "xmark.circle.fill")
                    .font(.system(size: 14))
                    .foregroundStyle(.secondary)
                    .frame(width: 22, height: 22)
            }
            .buttonStyle(.plain)
            .help(l10n.s.uninstallerCancel)
            .accessibilityLabel(l10n.s.uninstallerCancel)
        }
    }

    private var controls: some View {
        HStack(spacing: 8) {
            Text(strings.panelCaption)
                .font(.system(size: 10))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            Text("\(strings.running) \(runningCount)")
                .font(.system(size: 9.5, weight: .semibold, design: .rounded))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .layoutPriority(1)
            Button(action: BackgroundJobsListView.refresh) {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 11, weight: .semibold))
                    .frame(width: 24, height: 22)
            }
            .buttonStyle(.bordered)
            .controlSize(.mini)
            .help(refreshTitle)
            .accessibilityLabel(refreshTitle)
        }
        .panelCard()
    }
}
