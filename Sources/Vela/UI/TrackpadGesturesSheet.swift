import AppKit
import Carbon
import SwiftUI
import VelaCore

/// Compact, native Settings sheet for managing built-in & user-recorded Trackpad gestures.
struct TrackpadGesturesSheet: View {
    let service: TrackpadControlService
    @Environment(\.dismiss) private var dismiss

    @State private var editingBinding: TrackpadControlLogic.GestureBinding?
    @State private var isCreatingNew = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Header
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Trackpad Gestures")
                        .font(.system(size: 16, weight: .bold))
                    Text("Hold \(service.triggerKey.displayName) and draw a shape in the center pad.")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("Done") { dismiss() }
                    .buttonStyle(PillButtonStyle(fill: PanelStyle.raised))
            }
            .padding(18)

            Divider().overlay(PanelStyle.line)

            if isCreatingNew || editingBinding != nil {
                GestureEditorView(
                    existing: editingBinding,
                    onCancel: {
                        isCreatingNew = false
                        editingBinding = nil
                    },
                    onSave: { binding in
                        service.updateGestureBinding(binding)
                        isCreatingNew = false
                        editingBinding = nil
                    }
                )
            } else {
                listView
            }
        }
        .frame(width: 520, height: 470)
        .foregroundStyle(PanelStyle.text, PanelStyle.secondary)
        .background(PanelBackground())
    }

    private var listView: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(service.gestureBindings) { binding in
                        gestureRow(binding)
                        if binding.id != service.gestureBindings.last?.id {
                            Divider().overlay(PanelStyle.line).padding(.leading, 56)
                        }
                    }
                }
                .background(PanelStyle.card, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(PanelStyle.line, lineWidth: 0.5))
                .padding(16)
            }

            Divider().overlay(PanelStyle.line)

            HStack(spacing: 10) {
                Button("Reset Defaults") {
                    service.resetDefaultGestureBindings()
                }
                .buttonStyle(PillButtonStyle(fill: PanelStyle.raised))

                Spacer()

                Button {
                    isCreatingNew = true
                } label: {
                    Label("Add Gesture", systemImage: "plus")
                }
                .buttonStyle(PillButtonStyle(fill: PanelStyle.accent))
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 12)
        }
    }

    private func gestureRow(_ binding: TrackpadControlLogic.GestureBinding) -> some View {
        HStack(spacing: 12) {
            GestureShapeThumbnail(points: binding.previewPoints)
                .frame(width: 30, height: 30)
                .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Color.white.opacity(0.1), lineWidth: 0.6))

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(binding.name)
                        .font(.system(size: 13, weight: .semibold))
                    Text(binding.symbolLabel)
                        .font(.system(size: 10.5, weight: .bold, design: .rounded))
                        .foregroundStyle(PanelStyle.secondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1.5)
                        .background(PanelStyle.raised, in: Capsule())
                }
                HStack(spacing: 5) {
                    if let appPath = binding.target.appPath {
                        Image(nsImage: NSWorkspace.shared.icon(forFile: appPath))
                            .resizable()
                            .frame(width: 13, height: 13)
                    } else {
                        Image(systemName: binding.target.sfSymbol)
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                    }
                    Text(binding.target.displayTitle)
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }

            Spacer(minLength: 8)

            Button("Edit") {
                editingBinding = binding
            }
            .buttonStyle(PillButtonStyle(fill: PanelStyle.raised, height: 24))

            if !binding.isBuiltIn {
                Button {
                    service.removeGestureBinding(id: binding.id)
                } label: {
                    Image(systemName: "trash")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .frame(width: 24, height: 24)
                }
                .buttonStyle(.plain)
                .help("Delete gesture")
            }

            Toggle("", isOn: Binding(
                get: { binding.isEnabled },
                set: { enabled in
                    var updated = binding
                    updated.isEnabled = enabled
                    service.updateGestureBinding(updated)
                }
            ))
            .labelsHidden()
            .toggleStyle(BlueSwitchStyle())
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }
}

// MARK: - Mini Vector Thumbnail

private struct GestureShapeThumbnail: View {
    let points: [UnistrokeRecognizer.Point]

    var body: some View {
        GeometryReader { geo in
            if points.count >= 2 {
                let inset: CGFloat = 6
                let w = max(1, geo.size.width - inset * 2)
                let h = max(1, geo.size.height - inset * 2)
                Path { path in
                    for (idx, pt) in points.enumerated() {
                        let cg = CGPoint(x: inset + pt.x * w, y: inset + (1 - pt.y) * h)
                        if idx == 0 { path.move(to: cg) } else { path.addLine(to: cg) }
                    }
                }
                .stroke(Color(hex: "#DCEBFF").opacity(0.9), style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
            }
        }
    }
}

// MARK: - Draw-to-Record & Target Editor

private struct GestureEditorView: View {
    enum TargetKind: String, CaseIterable, Identifiable {
        case system = "System"
        case app = "App"
        case url = "URL"
        case shortcut = "Shortcut"
        var id: String { rawValue }
    }

    let existing: TrackpadControlLogic.GestureBinding?
    let onCancel: () -> Void
    let onSave: (TrackpadControlLogic.GestureBinding) -> Void

    @State private var name: String = ""
    @State private var symbolLabel: String = ""
    @State private var targetKind: TargetKind = .system
    @State private var selectedAction: TrackpadControlLogic.Action = .toggleVelaHub
    @State private var appPath: String = "/Applications/Safari.app"
    @State private var appName: String = "Safari"
    @State private var urlText: String = "https://"
    @State private var comboKeyCode: UInt16 = 0
    @State private var comboModifiers: UInt64 = 0
    @State private var comboLabel: String = ""
    @State private var isRecordingShortcut = false
    @State private var drawnPoints: [UnistrokeRecognizer.Point] = []
    @State private var shortcutMonitor: Any?

    private var isBuiltIn: Bool { existing?.isBuiltIn == true }

    private var canSave: Bool {
        let hasShape = isBuiltIn || drawnPoints.count >= 6 || (existing?.customPoints?.count ?? 0) >= 6
        let hasName = !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let hasTarget: Bool = switch targetKind {
        case .system: true
        case .app: !appPath.isEmpty
        case .url: TrackpadControlLogic.normalizedURL(from: urlText) != nil
        case .shortcut: !comboLabel.isEmpty
        }
        return hasShape && hasName && hasTarget
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            // Shape Drawing Canvas (for new or custom gestures)
            if !isBuiltIn {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("Draw a single-stroke shape")
                            .font(.system(size: 12, weight: .semibold))
                        Spacer()
                        if !drawnPoints.isEmpty {
                            Button("Clear") { drawnPoints = [] }
                                .font(.system(size: 11.5))
                                .buttonStyle(.plain)
                                .foregroundStyle(.secondary)
                        }
                    }

                    GeometryReader { geo in
                        ZStack {
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .fill(Color.white.opacity(0.055))
                                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(PanelStyle.line, lineWidth: 0.75))

                            if drawnPoints.isEmpty {
                                Text("Drag here to draw your gesture (e.g. C, S, L, checkmark)")
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(.secondary)
                            } else {
                                Path { path in
                                    for (idx, pt) in drawnPoints.enumerated() {
                                        let cg = CGPoint(x: pt.x * geo.size.width, y: (1 - pt.y) * geo.size.height)
                                        if idx == 0 { path.move(to: cg) } else { path.addLine(to: cg) }
                                    }
                                }
                                .stroke(Color(hex: "#DCEBFF"), style: StrokeStyle(lineWidth: 3, lineCap: .round, lineJoin: .round))
                            }
                        }
                        .contentShape(Rectangle())
                        .gesture(
                            DragGesture(minimumDistance: 2)
                                .onChanged { value in
                                    let nx = min(1, max(0, value.location.x / max(1, geo.size.width)))
                                    let ny = min(1, max(0, 1 - (value.location.y / max(1, geo.size.height))))
                                    let pt = UnistrokeRecognizer.Point(x: nx, y: ny)
                                    if value.translation == .zero || drawnPoints.isEmpty {
                                        drawnPoints = [pt]
                                    } else if let last = drawnPoints.last, hypot(pt.x - last.x, pt.y - last.y) >= 0.012 {
                                        drawnPoints.append(pt)
                                    }
                                }
                        )
                    }
                    .frame(height: 118)
                }
            }

            // Name & Short Badge
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Name").font(.system(size: 11.5)).foregroundStyle(.secondary)
                    TextField("e.g. Chrome", text: $name)
                        .textFieldStyle(.roundedBorder)
                        .disabled(isBuiltIn)
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text("Badge").font(.system(size: 11.5)).foregroundStyle(.secondary)
                    TextField("C", text: $symbolLabel)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 72)
                        .disabled(isBuiltIn)
                }
            }

            // Action Type Picker
            VStack(alignment: .leading, spacing: 8) {
                Text("Action").font(.system(size: 11.5)).foregroundStyle(.secondary)
                Picker("", selection: $targetKind) {
                    ForEach(TargetKind.allCases) { kind in
                        Text(kind.rawValue).tag(kind)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()

                targetDetailView
                    .padding(.top, 2)
            }

            Spacer(minLength: 0)

            HStack {
                Button("Cancel") {
                    stopShortcutRecording()
                    onCancel()
                }
                .buttonStyle(PillButtonStyle(fill: PanelStyle.raised))

                Spacer()

                Button("Save Gesture") {
                    stopShortcutRecording()
                    save()
                }
                .buttonStyle(PillButtonStyle(fill: PanelStyle.accent))
                .disabled(!canSave)
            }
        }
        .padding(18)
        .onAppear(perform: loadExisting)
        .onDisappear(perform: stopShortcutRecording)
    }

    @ViewBuilder
    private var targetDetailView: some View {
        switch targetKind {
        case .system:
            Picker("System action", selection: $selectedAction) {
                ForEach(TrackpadControlLogic.Action.allCases) { action in
                    Label(action.title, systemImage: action.sfSymbol).tag(action)
                }
            }
            .labelsHidden()
        case .app:
            HStack(spacing: 10) {
                if !appPath.isEmpty {
                    Image(nsImage: NSWorkspace.shared.icon(forFile: appPath))
                        .resizable()
                        .frame(width: 24, height: 24)
                }
                Text(appName.isEmpty ? "No app selected" : appName)
                    .font(.system(size: 13, weight: .medium))
                Spacer()
                Button("Choose App…") { pickApplication() }
                    .buttonStyle(PillButtonStyle(fill: PanelStyle.raised))
            }
            .padding(10)
            .background(PanelStyle.card, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        case .url:
            TextField("https://github.com", text: $urlText)
                .textFieldStyle(.roundedBorder)
        case .shortcut:
            HStack(spacing: 10) {
                Text(isRecordingShortcut ? "Press keys now…" : (comboLabel.isEmpty ? "No shortcut recorded" : comboLabel))
                    .font(.system(size: 13, weight: .semibold, design: .monospaced))
                    .foregroundStyle(isRecordingShortcut ? PanelStyle.accent : PanelStyle.text)
                Spacer()
                Button(isRecordingShortcut ? "Stop" : "Record Shortcut") {
                    isRecordingShortcut ? stopShortcutRecording() : startShortcutRecording()
                }
                .buttonStyle(PillButtonStyle(fill: isRecordingShortcut ? PanelStyle.accent : PanelStyle.raised))
            }
            .padding(10)
            .background(PanelStyle.card, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
    }

    private func loadExisting() {
        guard let existing else { return }
        name = existing.name
        symbolLabel = existing.symbolLabel
        if let custom = existing.customPoints {
            drawnPoints = custom
        }
        switch existing.target {
        case .system(let action):
            targetKind = .system
            selectedAction = action
        case .openApp(let path, let app):
            targetKind = .app
            appPath = path
            appName = app
        case .openURL(let url):
            targetKind = .url
            urlText = url
        case .keyCombo(let keyCode, let modifiers, let label):
            targetKind = .shortcut
            comboKeyCode = keyCode
            comboModifiers = modifiers
            comboLabel = label
        }
    }

    private func pickApplication() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.application]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        if panel.runModal() == .OK, let url = panel.url {
            appPath = url.path
            appName = url.deletingPathExtension().lastPathComponent
            if name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                name = appName
            }
            if symbolLabel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, let first = appName.first {
                symbolLabel = String(first).uppercased()
            }
        }
    }

    private func startShortcutRecording() {
        stopShortcutRecording()
        isRecordingShortcut = true
        shortcutMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
            if event.keyCode == 53 && flags.isEmpty { // Escape cancels recording
                stopShortcutRecording()
                return nil
            }
            var cgMask: CGEventFlags = []
            var symbols = ""
            if flags.contains(.control) { cgMask.insert(.maskControl); symbols += "⌃" }
            if flags.contains(.option) { cgMask.insert(.maskAlternate); symbols += "⌥" }
            if flags.contains(.shift) { cgMask.insert(.maskShift); symbols += "⇧" }
            if flags.contains(.command) { cgMask.insert(.maskCommand); symbols += "⌘" }
            let keyChar = (event.charactersIgnoringModifiers ?? "").uppercased()
            comboKeyCode = event.keyCode
            comboModifiers = cgMask.rawValue
            comboLabel = symbols + (keyChar.isEmpty ? "Key\(event.keyCode)" : keyChar)
            stopShortcutRecording()
            return nil
        }
    }

    private func stopShortcutRecording() {
        isRecordingShortcut = false
        if let monitor = shortcutMonitor {
            NSEvent.removeMonitor(monitor)
            shortcutMonitor = nil
        }
    }

    private func save() {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedBadge = symbolLabel.trimmingCharacters(in: .whitespacesAndNewlines)
        let badge = trimmedBadge.isEmpty ? String(trimmedName.prefix(1)).uppercased() : String(trimmedBadge.prefix(3))
        let target: TrackpadControlLogic.GestureTarget = switch targetKind {
        case .system: .system(selectedAction)
        case .app: .openApp(path: appPath, name: appName)
        case .url: .openURL(urlText.trimmingCharacters(in: .whitespacesAndNewlines))
        case .shortcut: .keyCombo(keyCode: comboKeyCode, modifiers: comboModifiers, label: comboLabel)
        }
        let customPts: [UnistrokeRecognizer.Point]? = isBuiltIn ? nil : drawnPoints
        let binding = TrackpadControlLogic.GestureBinding(
            id: existing?.id ?? "custom-\(UUID().uuidString.prefix(8))",
            symbolLabel: badge,
            name: trimmedName,
            target: target,
            isEnabled: existing?.isEnabled ?? true,
            isBuiltIn: isBuiltIn,
            customPoints: customPts
        )
        onSave(binding)
    }
}
