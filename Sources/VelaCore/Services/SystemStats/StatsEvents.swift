import AppKit
import Foundation
import IOKit
import IOKit.ps
import notify

/// What changed in the system. Delivered on the sampler queue, so handlers need no locking.
enum StatsEvent: Sendable { case power, thermal, volumes, bluetooth }

/// Notification-driven change sources that replace polling: power source / battery (the same notify keys behind
/// `IOPSNotificationCreateRunLoopSource`, delivered straight to a dispatch queue instead of the main run loop), thermal state,
/// volume mount / unmount / rename, and Bluetooth peripheral connect / disconnect (IOKit matching notifications).
/// Costs nothing until the system posts something.
final class StatsEventSources {
    private let queue: DispatchQueue
    private let handler: @Sendable (StatsEvent) -> Void
    private var powerToken: Int32 = NOTIFY_TOKEN_INVALID
    private var btPort: IONotificationPortRef?
    private var btIterators: [io_iterator_t] = []

    /// Retained box handed to the C IOKit callback as its refcon.
    private final class Box { let fire: @Sendable () -> Void; init(_ f: @escaping @Sendable () -> Void) { fire = f } }
    private var btBox: Unmanaged<Box>?

    init(queue: DispatchQueue, handler: @escaping @Sendable (StatsEvent) -> Void) {
        self.queue = queue
        self.handler = handler
    }

    func start(power: Bool, thermal: Bool, volumes: Bool, bluetooth: Bool) {
        // Cheap and idempotent: each source is only (un)registered when its need changes.
        setPower(power)
        setThermal(thermal)
        setVolumes(volumes)
        setBluetooth(bluetooth)
    }

    func stop() {
        setPower(false); setThermal(false); setVolumes(false); setBluetooth(false)
    }

    private var thermalObserver: NSObjectProtocol?
    private var volumeObservers: [NSObjectProtocol] = []

    private func setPower(_ on: Bool) {
        if on, powerToken == NOTIFY_TOKEN_INVALID {
            let h = handler
            notify_register_dispatch(kIOPSNotifyAnyPowerSource, &powerToken, queue) { _ in h(.power) }
        } else if !on, powerToken != NOTIFY_TOKEN_INVALID {
            notify_cancel(powerToken); powerToken = NOTIFY_TOKEN_INVALID
        }
    }

    private func setThermal(_ on: Bool) {
        if on, thermalObserver == nil {
            let q = queue, h = handler
            thermalObserver = NotificationCenter.default.addObserver(forName: ProcessInfo.thermalStateDidChangeNotification, object: nil, queue: nil) { _ in
                q.async { h(.thermal) }
            }
        } else if !on, let o = thermalObserver {
            NotificationCenter.default.removeObserver(o); thermalObserver = nil
        }
    }

    private func setVolumes(_ on: Bool) {
        if on, volumeObservers.isEmpty {
            let q = queue, h = handler
            let nc = NSWorkspace.shared.notificationCenter
            volumeObservers = [NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification, NSWorkspace.didRenameVolumeNotification].map {
                nc.addObserver(forName: $0, object: nil, queue: nil) { _ in q.async { h(.volumes) } }
            }
        } else if !on, !volumeObservers.isEmpty {
            for o in volumeObservers { NSWorkspace.shared.notificationCenter.removeObserver(o) }
            volumeObservers = []
        }
    }

    private func setBluetooth(_ on: Bool) {
        guard on != (btPort != nil) else { return }
        guard on else {
            for it in btIterators { IOObjectRelease(it) }
            btIterators = []
            if let p = btPort { IONotificationPortDestroy(p) }
            btPort = nil
            btBox?.release(); btBox = nil
            return
        }
        guard let port = IONotificationPortCreate(kIOMainPortDefault) else { return }
        IONotificationPortSetDispatchQueue(port, queue)
        let h = handler
        let box = Unmanaged.passRetained(Box { h(.bluetooth) })
        let cb: IOServiceMatchingCallback = { refcon, iterator in
            // Draining re-arms the notification. The initial drain (at registration) must not count as a change.
            var changed = false
            while case let obj = IOIteratorNext(iterator), obj != 0 { IOObjectRelease(obj); changed = true }
            if changed, let refcon { Unmanaged<Box>.fromOpaque(refcon).takeUnretainedValue().fire() }
        }
        var iterators: [io_iterator_t] = []
        for cls in ["AppleDeviceManagementHIDEventService", "IOBluetoothDevice"] {
            for kind in [kIOFirstMatchNotification, kIOTerminatedNotification] {
                var it: io_iterator_t = 0
                guard IOServiceAddMatchingNotification(port, kind, IOServiceMatching(cls), cb, box.toOpaque(), &it) == KERN_SUCCESS else { continue }
                // Silent initial drain: only changes after registration count.
                while case let obj = IOIteratorNext(it), obj != 0 { IOObjectRelease(obj) }
                iterators.append(it)
            }
        }
        btPort = port; btIterators = iterators; btBox = box
    }

    deinit {
        // Owned by the sampler; `stop()` has run by then. Defensive cleanup for the C resources only.
        if powerToken != NOTIFY_TOKEN_INVALID { notify_cancel(powerToken) }
        if let p = btPort { IONotificationPortDestroy(p) }
        btBox?.release()
        for it in btIterators { IOObjectRelease(it) }
    }
}
