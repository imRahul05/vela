import AppKit
import Foundation
import VelaCore

/// Opens the share shelf when a file is dragged near the notch, and closes it on an outside click or Esc.
///
/// Drag detection reuses the notch's existing global mouse monitor (no new permission): on `leftMouseDragged`
/// it first checks, with plain maths, whether the pointer is in the zone under the notch, and only then asks
/// the drag pasteboard whether a *new* drag carrying file URLs is running. Nothing runs between drags.
@MainActor
final class ShareShelfController {
    private let model = ShareShelfModel.shared
    private weak var panel: NSPanel?
    private let isPointInteractive: (NSPoint) -> Bool
    private let isNotchHidden: () -> Bool
    private let refreshTransparency: () -> Void

    /// Drag pasteboard change count when the last gesture ended; a different value means a new drag.
    private var settledDragCount = NSPasteboard(name: .drag).changeCount
    /// Files of the current drag: nil = not looked yet in this gesture, [] = not a file drag.
    private var dragFiles: [URL]?
    private var clickMonitor: Any?
    private var escMonitor: Any?

    init(
        panel: NSPanel,
        isPointInteractive: @escaping (NSPoint) -> Bool,
        isNotchHidden: @escaping () -> Bool,
        refreshTransparency: @escaping () -> Void
    ) {
        self.panel = panel
        self.isPointInteractive = isPointInteractive
        self.isNotchHidden = isNotchHidden
        self.refreshTransparency = refreshTransparency
        model.onVisibilityChange = { [weak self] open in self?.syncDismissMonitors(open: open) }
    }

    /// Fed by NotchWindowController's existing mouse monitors.
    func handle(_ type: NSEvent.EventType) {
        switch type {
        case .leftMouseDragged:
            handleDragged()
        case .leftMouseUp:
            handleMouseUp()
        case .mouseMoved:
            // Safety net: if a mouse-up was missed, the first plain move ends the drag.
            if model.isDragging, NSEvent.pressedMouseButtons == 0 { handleMouseUp() }
        default:
            break
        }
    }

    private func handleDragged() {
        guard model.shelfEnabled, !model.isDragging, !model.isLinking, !isNotchHidden(), let panel else { return }
        let zone = ShareShelfLogic.dragZone(screenFrame: panel.frame, notchWidth: 200)
        guard NSMouseInRect(NSEvent.mouseLocation, zone, false) else { return } // the screen's top edge counts

        if dragFiles == nil {
            let pasteboard = NSPasteboard(name: .drag)
            if pasteboard.changeCount == settledDragCount {
                dragFiles = [] // stale contents from an earlier drag
            } else {
                let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
                dragFiles = urls.filter(\.isFileURL)
            }
        }
        guard let files = dragFiles, !files.isEmpty else { return }

        model.beginDrag(files: files)
        // The panel normally never flips mid-drag; here it must take the drag so the shelf's drop targets work.
        panel.ignoresMouseEvents = false
    }

    private func handleMouseUp() {
        settledDragCount = NSPasteboard(name: .drag).changeCount
        dragFiles = nil
        guard model.isDragging else { return }
        // SwiftUI's drop handlers run around mouse-up; give them a moment before deciding the drag missed the shelf.
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(250))
            guard let self else { return }
            self.model.endDrag()
            self.refreshTransparency()
        }
    }

    // MARK: Dismissal

    /// While the shelf is open: a click outside the notch, or Esc, closes it. A running transfer or an
    /// Accept/Decline question stays until it is answered, and so does linking: it is finished by clicking
    /// in the browser. A key session only hides: its transfers carry on behind the notch's indicator.
    private func syncDismissMonitors(open: Bool) {
        refreshTransparency()
        if open {
            if clickMonitor == nil {
                clickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
                    Task { @MainActor [weak self] in self?.dismissIfOutside() }
                }
            }
            if escMonitor == nil {
                escMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] event in
                    guard event.keyCode == 53 else { return }
                    Task { @MainActor [weak self] in self?.dismissIfAllowed() }
                }
            }
        } else {
            if let m = clickMonitor { NSEvent.removeMonitor(m); clickMonitor = nil }
            if let m = escMonitor { NSEvent.removeMonitor(m); escMonitor = nil }
        }
    }

    private func dismissIfOutside() {
        guard !isPointInteractive(NSEvent.mouseLocation) else { return }
        dismissIfAllowed()
    }

    private func dismissIfAllowed() {
        guard model.isOpen, !model.isDragging else { return }
        switch model.screen {
        case .incoming, .link, .linkRequest:
            return
        case .sending where model.batch?.isKey != true:
            return
        default:
            model.close()
        }
    }
}
