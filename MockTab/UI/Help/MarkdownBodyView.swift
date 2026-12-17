// MockTab — native macOS driver for supported drawing tablets
// SPDX-FileCopyrightText: 2026 Jay Petronis (Cyzor)
// SPDX-License-Identifier: GPL-3.0-or-later

import SwiftUI

/// A Help section's Markdown in one `DocumentText`, so a selection spans
/// the whole section.
struct MarkdownBodyView: View {

    let source: String
    var fontSizeStep: Int = 0

    var body: some View {
        DocumentText(blocks: DocumentText.markdown(source), style: .init(
            size: 13 + CGFloat(fontSizeStep), scalesWithTextSize: false, accentHeadings: true))
    }
}
