// MockTab — native macOS driver for supported drawing tablets
// SPDX-FileCopyrightText: 2026 Jay Petronis (Cyzor)
// SPDX-License-Identifier: GPL-3.0-or-later

import SwiftUI

/// Root view of the help window.
///
/// `HelpWindowController` owns this view and passes itself as the controller
/// so the sidebar selection is preserved across show/hide cycles.
struct HelpPanelView: View {

    @ObservedObject var controller: HelpWindowController

    var body: some View {
        NavigationSplitView(columnVisibility: .constant(.all)) {
            List(selection: $controller.selectedSection) {
                ForEach(matchingSections) { section in
                    Label(section.title, systemImage: section.systemImage)
                        .tag(section)
                }
                if matchingSections.isEmpty {
                    Text(String(localized: "No Matches", comment: "Help sidebar: no section contains the search text"))
                        .foregroundStyle(.secondary)
                }
            }
            .navigationSplitViewColumnWidth(min: 160, ideal: Self.sidebarWidth, max: max(220, Self.sidebarWidth))
        } detail: {
            HelpDetailView(section: controller.selectedSection,
                           fontSizeStep: controller.fontSizeStep,
                           highlight: query,
                           findStep: controller.findStep,
                           startAtEnd: controller.findFromEnd == controller.selectedSection,
                           onPassedEnd: moveToMatchingSection)
        }
        .searchable(text: $controller.searchText, placement: .toolbar,
                    prompt: String(localized: "Search Help", comment: "Help window toolbar: search field placeholder"))
        // Opens the first matching section when the open one has no match.
        .onChange(of: controller.searchText) { _ in
            controller.findFromEnd = nil
            if let first = matchingSections.first, !matchingSections.contains(controller.selectedSection) {
                controller.selectedSection = first
            }
        }
        .navigationSplitViewStyle(.prominentDetail)
        .frame(minWidth: 520, minHeight: 380)
        .toolbar {
            ToolbarItem(placement: .automatic) {
                ControlGroup {
                    Button {
                        controller.fontSizeStep = max(
                            HelpWindowController.fontSizeStepRange.lowerBound,
                            controller.fontSizeStep - 1)
                    } label: {
                        Image(systemName: "textformat.size.smaller")
                    }
                    .disabled(controller.fontSizeStep <= HelpWindowController.fontSizeStepRange.lowerBound)
                    .accessibilityLabel("Decrease text size")

                    Button {
                        controller.fontSizeStep = min(
                            HelpWindowController.fontSizeStepRange.upperBound,
                            controller.fontSizeStep + 1)
                    } label: {
                        Image(systemName: "textformat.size.larger")
                    }
                    .disabled(controller.fontSizeStep >= HelpWindowController.fontSizeStepRange.upperBound)
                    .accessibilityLabel("Increase text size")
                }
                .help(String(localized: "Decrease or increase text size",
                             comment: "Help window toolbar: font size control tooltip"))
            }
        }
    }
}

extension HelpPanelView {
    /// Wide enough for the longest section title in this language, bold as
    /// when selected, plus the icon and the list's insets.
    static let sidebarWidth: CGFloat = {
        let font = NSFont.systemFont(ofSize: NSFont.systemFontSize, weight: .semibold)
        let longest = HelpSection.allCases.map {
            ($0.title as NSString).size(withAttributes: [.font: font]).width
        }.max() ?? 0
        return max(180, ceil(longest) + 64)
    }()

    private var query: String { controller.searchText.trimmingCharacters(in: .whitespaces) }

    /// Find Next past the last match opens the next section that has one;
    /// Find Previous past the first opens the previous section at its end.
    private func moveToMatchingSection(forward: Bool) -> Bool {
        let sections = matchingSections
        guard sections.count > 1, let index = sections.firstIndex(of: controller.selectedSection) else { return false }
        let next = (index + (forward ? 1 : sections.count - 1)) % sections.count
        controller.findFromEnd = forward ? nil : sections[next]
        controller.selectedSection = sections[next]
        return true
    }

    private var matchingSections: [HelpSection] {
        query.isEmpty ? HelpSection.allCases
            : HelpSection.allCases.filter { HelpContent.shared.section($0, contains: query) }
    }
}

// MARK: - Detail

private struct HelpDetailView: View {

    let section: HelpSection
    let fontSizeStep: Int
    let highlight: String
    let findStep: ScrollingDocumentText.FindStep
    let startAtEnd: Bool
    let onPassedEnd: (Bool) -> Bool

    var body: some View {
        ScrollingDocumentText(
            blocks: DocumentText.markdown(section.markdownSource),
            style: .init(size: 13 + CGFloat(fontSizeStep), scalesWithTextSize: false, accentHeadings: true),
            highlight: highlight,
            findStep: findStep,
            startAtEnd: startAtEnd,
            onPassedEnd: onPassedEnd)
    }
}
