// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import SwiftUI

struct BackgroundJobsView: View {
    @ObservedObject private var l10n = L10n.shared
    @ObservedObject private var service = BackgroundJobsService.shared

    private var strings: BackgroundJobsFeatureStrings { FeatureStrings.backgroundJobs(l10n.language) }
    private var refreshTitle: String { FeatureStrings.portManager(l10n.language).refresh }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 9) {
                Image(systemName: AppFeature.backgroundJobs.symbolName)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Color.accentColor)
                Text(strings.title).font(.headline)
                Spacer()
                if service.isRefreshing { ProgressView().controlSize(.small) }
                Button(action: BackgroundJobsListView.refresh) {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 11, weight: .semibold))
                }
                .buttonStyle(.plain)
                .help(refreshTitle)
                .accessibilityLabel(refreshTitle)
            }
            .padding(.horizontal, 14).padding(.top, 10).padding(.bottom, 8)
            Divider()
            BackgroundJobsListView()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onAppear { BackgroundJobsListView.refresh() }
    }
}
