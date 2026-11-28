import AppKit
import SwiftUI
import VelaCore

struct BrowsersTabView: View {
    let store: VelaStore
    @State private var queryText: String = ""
    @FocusState private var isSearchFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            // Quick URL / Search bar
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.white.opacity(0.45))

                TextField(
                    "URL, localhost:3000, or search in \(store.selectedBrowser?.name ?? "Browser")…",
                    text: $queryText
                )
                .textFieldStyle(.plain)
                .font(.system(size: 12))
                .foregroundStyle(.white)
                .focused($isSearchFocused)
                .onSubmit { submitQuery() }

                if !queryText.isEmpty {
                    Button {
                        submitQuery()
                    } label: {
                        Image(systemName: "arrow.right.circle.fill")
                            .font(.system(size: 15))
                            .foregroundStyle(Color(hex: "#6EA8FF"))
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Color.white.opacity(0.07))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.11), lineWidth: 0.75)
            )

            // Installed Browsers Dock
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(store.installedBrowsers) { browser in
                        BrowserTile(
                            browser: browser,
                            icon: store.browserService.icon(for: browser),
                            isSelected: store.selectedBrowser?.id == browser.id,
                            onSelect: {
                                store.selectedBrowserId = browser.id
                            },
                            onLaunch: {
                                store.selectedBrowserId = browser.id
                                store.browserService.launchOrFocus(browser)
                                store.collapse()
                            }
                        )
                    }
                }
            }

            // Optional on-demand active tab peek (only when user enables it)
            if store.activeTabPeekEnabled,
               let browser = store.selectedBrowser,
               let tab = store.activeTabsByBrowser[browser.id] {
                HStack(spacing: 8) {
                    Image(systemName: "macwindow")
                        .font(.system(size: 11))
                        .foregroundStyle(.white.opacity(0.5))
                    VStack(alignment: .leading, spacing: 1) {
                        Text(tab.title)
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(.white.opacity(0.85))
                            .lineLimit(1)
                        if let host = tab.url?.host() {
                            Text(host)
                                .font(.system(size: 10))
                                .foregroundStyle(.white.opacity(0.42))
                        }
                    }
                    Spacer()
                    Button("Jump") {
                        store.browserService.launchOrFocus(browser)
                        store.collapse()
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 10.5, weight: .semibold))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(Color.white.opacity(0.1), in: Capsule())
                    .foregroundStyle(.white.opacity(0.9))
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(Color.white.opacity(0.045))
                )
            } else {
                HStack(spacing: 6) {
                    Text("Click a browser to target • Double-click to open")
                        .font(.system(size: 10))
                        .foregroundStyle(.white.opacity(0.38))
                    Spacer()
                }
            }
        }
        .onAppear {
            if store.activeTabPeekEnabled {
                store.refreshActiveTabsOnDemand()
            }
        }
    }

    private func submitQuery() {
        guard let browser = store.selectedBrowser else { return }
        let trimmed = queryText.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            store.browserService.launchOrFocus(browser)
        } else {
            store.browserService.openInput(trimmed, in: browser)
        }
        queryText = ""
        store.collapse()
    }
}

private struct BrowserTile: View {
    let browser: InstalledBrowser
    let icon: NSImage
    let isSelected: Bool
    let onSelect: () -> Void
    let onLaunch: () -> Void

    @State private var isHovered = false

    private var shortName: String {
        browser.name
            .replacingOccurrences(of: "Google ", with: "")
            .replacingOccurrences(of: " Browser", with: "")
    }

    var body: some View {
        VStack(spacing: 4) {
            Image(nsImage: icon)
                .resizable()
                .interpolation(.high)
                .frame(width: 24, height: 24)

            Text(shortName)
                .font(.system(size: 10, weight: isSelected ? .semibold : .medium))
                .foregroundStyle(.white.opacity(isSelected ? 0.95 : 0.65))
                .lineLimit(1)
        }
        .frame(width: 74, height: 54)
        .background(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .fill(Color.white.opacity(isSelected ? 0.13 : (isHovered ? 0.08 : 0.04)))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .strokeBorder(
                    isSelected ? Color(hex: "#6EA8FF").opacity(0.75) : Color.white.opacity(0.07),
                    lineWidth: isSelected ? 1 : 0.75
                )
        )
        .contentShape(Rectangle())
        .onHover { isHovered = $0 }
        .onTapGesture(count: 2, perform: onLaunch)
        .onTapGesture(count: 1, perform: onSelect)
    }
}
