// MockTab — native macOS driver for supported drawing tablets
// SPDX-FileCopyrightText: 2026 Jay Petronis (Cyzor)
// SPDX-License-Identifier: GPL-3.0-or-later

import SwiftUI

/// Missing permissions, atop every pane: the tablet can look alive in the
/// Info gauges while MockTab can't act on it. Each need gets its own
/// numbered heading, line of steps, and button, so two read as two
/// tasks, not a choice. A grouped Form's section supplies the shape and
/// the fill; see `PermissionBannerSection`.
struct PermissionBanner: View {
    let needs: PermissionNeeds

    var body: some View {
        let all = needs.all
        if !all.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                ForEach(Array(all.enumerated()), id: \.element) { index, need in
                    if index > 0 { Divider() }
                    request(need, number: all.count > 1 ? index + 1 : nil)
                }
            }
            .padding(.vertical, 6)
        }
    }

    /// Numbered when there are two, so they read as steps; a lone request
    /// keeps the warning triangle.
    private func request(_ need: PermissionNeed, number: Int?) -> some View {
        HStack(alignment: .center, spacing: 10) {
            Image(systemName: number.map { "\($0).circle.fill" } ?? "exclamationmark.triangle.fill")
                .font(.system(size: 22))
                .foregroundStyle(number == nil ? AnyShapeStyle(Color.orange) : AnyShapeStyle(.primary))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(need.notice)
                    .appFont(.headline)
                    .fixedSize(horizontal: false, vertical: true)
                if let hint = need.hint {
                    Text(hint)
                        .appFont(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 10)
            Button(need.buttonTitle) { need.perform() }
        }
    }
}

/// The banner as a grouped-Form section, so it takes the same shape, fill,
/// and margins as the sections beneath it.
struct PermissionBannerSection: View {
    let needs: PermissionNeeds

    var body: some View {
        if !needs.isEmpty {
            Section { PermissionBanner(needs: needs) }
        }
    }
}

/// The banner atop a pane with no Form of its own: a grouped Form that
/// holds only the banner's section and stays as tall as its content.
struct StandalonePermissionBanner: View {
    let needs: PermissionNeeds

    var body: some View {
        if !needs.isEmpty {
            Form { PermissionBannerSection(needs: needs) }
                .formStyle(.grouped)
                .scrollContentBackground(.hidden)
                .scrollDisabled(true)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
