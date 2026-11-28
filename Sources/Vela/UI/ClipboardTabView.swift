import AppKit
import SwiftUI
import VelaCore

struct ClipboardTabView: View {
    @Bindable var store: VelaStore

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            // Search + Pinned Filter Bar
            HStack(spacing: 6) {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 11))
                        .foregroundStyle(.white.opacity(0.45))
                    TextField("Search text, app, or screenshot OCR…", text: $store.clipboardSearchQuery)
                        .textFieldStyle(.plain)
                        .font(.system(size: 11.5))
                        .foregroundStyle(.white)
                    if !store.clipboardSearchQuery.isEmpty {
                        Button {
                            store.clipboardSearchQuery = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 11))
                                .foregroundStyle(.white.opacity(0.45))
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 6)
                .background(Color.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.1), lineWidth: 0.75)
                )

                Button {
                    withAnimation(.snappy(duration: 0.18)) {
                        store.clipboardPinnedOnly.toggle()
                    }
                } label: {
                    Image(systemName: store.clipboardPinnedOnly ? "pin.fill" : "pin")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(store.clipboardPinnedOnly ? Color(hex: "#FBBF24") : .white.opacity(0.6))
                        .frame(width: 26, height: 26)
                        .background(
                            (store.clipboardPinnedOnly ? Color(hex: "#FBBF24").opacity(0.16) : Color.white.opacity(0.07)),
                            in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                        )
                }
                .buttonStyle(.plain)
                .help("Show Pinned Only")
            }

            // Copy confirmation pill
            if let feedback = store.clipboardFeedback {
                HStack(spacing: 5) {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 10.5))
                        .foregroundStyle(Color(hex: "#34D399"))
                    Text(feedback)
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(.white.opacity(0.9))
                    Spacer()
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 4)
                .background(Color(hex: "#34D399").opacity(0.12), in: Capsule())
            }

            // History list or empty state
            if store.filteredClipboardItems.isEmpty {
                VStack(spacing: 5) {
                    Text(store.clipboardItems.isEmpty
                         ? "Copy anything to see it here"
                         : "No matches for \"\(store.clipboardSearchQuery)\"")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(.white.opacity(0.72))
                    Text("Passwords & password managers are automatically skipped.")
                        .font(.system(size: 9.5))
                        .foregroundStyle(.white.opacity(0.4))
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 18)
            } else {
                ScrollView(.vertical, showsIndicators: false) {
                    LazyVStack(spacing: 5) {
                        ForEach(store.filteredClipboardItems.prefix(25)) { item in
                            ClipboardRowCard(
                                item: item,
                                appIcon: store.clipboardService.appIcon(forBundleId: item.sourceAppBundleId),
                                onCopy: { store.copyClipboardItem(item, asPlainText: false) },
                                onCopyPlain: { store.copyClipboardItem(item, asPlainText: true) },
                                onTogglePin: { store.togglePinClipboardItem(item) },
                                onDelete: { store.deleteClipboardItem(item) }
                            )
                        }
                    }
                }
                .frame(maxHeight: 150)

                HStack {
                    Text("\(store.clipboardItems.count) items · Private & local")
                        .font(.system(size: 9.5))
                        .foregroundStyle(.white.opacity(0.4))
                    Spacer()
                    Button("Clear Unpinned") {
                        store.clearUnpinnedClipboardItems()
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(.white.opacity(0.55))
                }
            }
        }
    }
}

private struct ClipboardRowCard: View {
    let item: ClipboardItem
    let appIcon: NSImage?
    let onCopy: () -> Void
    let onCopyPlain: () -> Void
    let onTogglePin: () -> Void
    let onDelete: () -> Void

    @State private var isHovered = false

    var body: some View {
        HStack(spacing: 8) {
            // Source app icon or thumbnail
            if item.kind == .image, let data = item.thumbnailData, let img = NSImage(data: data) {
                Image(nsImage: img)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .frame(width: 28, height: 22)
                    .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
            } else if let icon = appIcon {
                Image(nsImage: icon)
                    .resizable()
                    .frame(width: 16, height: 16)
            } else {
                Image(systemName: item.kind == .link ? "link" : (item.kind == .file ? "doc" : "text.alignleft"))
                    .font(.system(size: 11))
                    .foregroundStyle(.white.opacity(0.5))
                    .frame(width: 16, height: 16)
            }

            VStack(alignment: .leading, spacing: 1.5) {
                HStack(spacing: 4) {
                    if item.isPinned {
                        Image(systemName: "pin.fill")
                            .font(.system(size: 8.5))
                            .foregroundStyle(Color(hex: "#FBBF24"))
                    }
                    Text(item.sourceAppName ?? item.kind.rawValue.capitalized)
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.52))
                    if item.kind == .image && item.ocrText != nil {
                        Text("OCR")
                            .font(.system(size: 8, weight: .semibold))
                            .foregroundStyle(Color(hex: "#38BDF8"))
                            .padding(.horizontal, 4)
                            .padding(.vertical, 1)
                            .background(Color(hex: "#38BDF8").opacity(0.14), in: Capsule())
                    }
                    Spacer()
                    if !isHovered {
                        Text(item.timestamp, style: .relative)
                            .font(.system(size: 9))
                            .foregroundStyle(.white.opacity(0.35))
                    }
                }

                Text(item.previewLine)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.white.opacity(0.92))
                    .lineLimit(1)
            }

            if isHovered {
                HStack(spacing: 4) {
                    Button(action: onCopyPlain) {
                        Text("T")
                            .font(.system(size: 9.5, weight: .bold, design: .serif))
                            .foregroundStyle(.white.opacity(0.8))
                            .frame(width: 20, height: 20)
                            .background(Color.white.opacity(0.1), in: Circle())
                    }
                    .buttonStyle(.plain)
                    .help(item.kind == .image ? "Copy OCR Text" : "Copy as Plain Text")

                    Button(action: onTogglePin) {
                        Image(systemName: item.isPinned ? "pin.slash.fill" : "pin")
                            .font(.system(size: 9.5))
                            .foregroundStyle(item.isPinned ? Color(hex: "#FBBF24") : .white.opacity(0.75))
                            .frame(width: 20, height: 20)
                            .background(Color.white.opacity(0.1), in: Circle())
                    }
                    .buttonStyle(.plain)
                    .help(item.isPinned ? "Unpin" : "Pin")

                    Button(action: onDelete) {
                        Image(systemName: "xmark")
                            .font(.system(size: 8.5, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.6))
                            .frame(width: 20, height: 20)
                            .background(Color.white.opacity(0.08), in: Circle())
                    }
                    .buttonStyle(.plain)
                    .help("Delete")
                }
            }
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(Color.white.opacity(isHovered ? 0.09 : 0.04))
        )
        .contentShape(Rectangle())
        .onHover { isHovered = $0 }
        .onTapGesture(perform: onCopy)
    }
}
