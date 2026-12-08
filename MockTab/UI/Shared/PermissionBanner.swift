// MockTab — native macOS driver for supported drawing tablets
// SPDX-FileCopyrightText: 2026 Jay Petronis (Cyzor)
// SPDX-License-Identifier: GPL-3.0-or-later

import SwiftUI

/// Missing permissions, atop every pane: the tablet can look alive in the
/// Info gauges while MockTab can't act on it. Each need gets its own
/// numbered heading, line of steps, and button, so two read as two
/// tasks, not a choice.
struct PermissionBanner: View {
    let needs: PermissionNeeds
    /// In a Form row, which supplies the shape and the fill.
    var fillsRow = false

    var body: some View {
        let all = needs.all
        if !all.isEmpty {
            let requests = VStack(alignment: .leading, spacing: 10) {
                ForEach(Array(all.enumerated()), id: \.element) { index, need in
                    if index > 0 { Divider() }
                    request(need, number: all.count > 1 ? index + 1 : nil)
                }
            }
            if fillsRow {
                requests.padding(.vertical, 6)
            } else {
                requests
                    .padding(12)
                    .background(.quaternary)
                    .clipShape(RoundedRectangle(cornerRadius: 6))
            }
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
