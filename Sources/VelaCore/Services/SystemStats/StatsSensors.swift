import Foundation
import IOKit

// Private-but-long-stable IOKit HID entry points (no entitlement needed). Declared by symbol name so no headers are required.
@_silgen_name("IOHIDEventSystemClientCreate")
private func _hidClientCreate(_ allocator: CFAllocator?) -> Unmanaged<CFTypeRef>?
@_silgen_name("IOHIDEventSystemClientSetMatching")
private func _hidSetMatching(_ client: CFTypeRef, _ matching: CFDictionary) -> Int32
@_silgen_name("IOHIDEventSystemClientCopyServices")
private func _hidCopyServices(_ client: CFTypeRef) -> Unmanaged<CFArray>?
@_silgen_name("IOHIDServiceClientCopyProperty")
private func _hidServiceProperty(_ service: CFTypeRef, _ key: CFString) -> Unmanaged<CFTypeRef>?
@_silgen_name("IOHIDServiceClientCopyEvent")
private func _hidServiceEvent(_ service: CFTypeRef, _ type: Int64, _ options: Int32, _ timeout: Int64) -> Unmanaged<CFTypeRef>?
@_silgen_name("IOHIDEventGetFloatValue")
private func _hidEventFloat(_ event: CFTypeRef, _ field: Int32) -> Double

/// Apple Silicon die temperatures via the AppleVendor temperature HID sensors.
final class HIDTemperatureReader {
    private var client: CFTypeRef?
    private var services: [(name: String, service: CFTypeRef)] = []

    init() {
        guard let c = _hidClientCreate(kCFAllocatorDefault)?.takeRetainedValue() else { return }
        let matching: [String: Any] = ["PrimaryUsagePage": 0xff00, "PrimaryUsage": 0x0005]
        _ = _hidSetMatching(c, matching as CFDictionary)
        client = c
        if let list = _hidCopyServices(c)?.takeRetainedValue() as? [CFTypeRef] {
            for s in list {
                let name = (_hidServiceProperty(s, "Product" as CFString)?.takeRetainedValue() as? String) ?? "sensor"
                services.append((name, s))
            }
        }
    }

    func read() -> [StatsSensors.Temp] {
        let tempType: Int64 = 15 // kIOHIDEventTypeTemperature
        var out: [StatsSensors.Temp] = []
        for (name, s) in services {
            guard let ev = _hidServiceEvent(s, tempType, 0, 0)?.takeRetainedValue() else { continue }
            let v = _hidEventFloat(ev, Int32(tempType << 16))
            if v.isFinite, v > -40, v < 150 { out.append(.init(name: name, celsius: v)) }
        }
        return out
    }

    /// CPU = average of CPU-die sensors, GPU = average of GPU sensors, SoC = remaining die sensors / hottest overall.
    static func summarize(_ temps: [StatsSensors.Temp]) -> (cpu: Double?, gpu: Double?, soc: Double?) {
        func avg(_ xs: [Double]) -> Double? { xs.isEmpty ? nil : xs.reduce(0, +) / Double(xs.count) }
        let lower = temps.map { ($0.name.lowercased(), $0.celsius) }
        let cpu = avg(lower.filter { $0.0.contains("tdie") || $0.0.contains("acc mtr") || $0.0.contains("cpu") }.map(\.1))
        let gpu = avg(lower.filter { $0.0.contains("gpu") }.map(\.1))
        let soc = avg(lower.filter { $0.0.contains("soc") }.map(\.1))
        return (cpu, gpu, soc)
    }
}

/// MacBook built-in Ambient Light Sensor (lux) reusing the same IOHIDEventSystemClient bindings as HIDTemperatureReader.
final class AmbientLightReader {
    private var client: CFTypeRef?
    private var services: [CFTypeRef] = []

    init() {
        guard let c = _hidClientCreate(kCFAllocatorDefault)?.takeRetainedValue() else { return }
        let matching: [String: Any] = ["PrimaryUsagePage": 0xff00, "PrimaryUsage": 0x0004]
        _ = _hidSetMatching(c, matching as CFDictionary)
        client = c
        if let list = _hidCopyServices(c)?.takeRetainedValue() as? [CFTypeRef] {
            services = list
        }
    }

    var isAvailable: Bool { !services.isEmpty }

    /// Returns room illuminance in lux, or nil if no ALS service responds (e.g. lid closed or Mac mini/Studio).
    func readLux() -> Double? {
        let alsType: Int64 = 12 // kIOHIDEventTypeAmbientLightSensor
        for s in services {
            guard let ev = _hidServiceEvent(s, alsType, 0, 0)?.takeRetainedValue() else { continue }
            let lux = _hidEventFloat(ev, Int32(alsType << 16))
            if lux.isFinite, lux >= 0, lux < 100_000 { return lux }
        }
        return nil
    }
}

/// Read-only AppleSMC user client: fan speeds and total system power.
final class SMCReader {
    private struct Version { var major: UInt8 = 0, minor: UInt8 = 0, build: UInt8 = 0, reserved: UInt8 = 0; var release: UInt16 = 0 }
    private struct PLimit { var version: UInt16 = 0, length: UInt16 = 0; var cpu: UInt32 = 0, gpu: UInt32 = 0, mem: UInt32 = 0 }
    private struct KeyInfo { var dataSize: UInt32 = 0, dataType: UInt32 = 0; var attributes: UInt8 = 0; var pad: (UInt8, UInt8, UInt8) = (0, 0, 0) }
    private typealias Bytes32 = (UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
                                 UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8)
    private struct KeyData {
        var key: UInt32 = 0
        var vers = Version()
        var pLimit = PLimit()
        var keyInfo = KeyInfo()
        var result: UInt8 = 0, status: UInt8 = 0, data8: UInt8 = 0
        var data32: UInt32 = 0
        var bytes: Bytes32 = (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0)
    }

    private var conn: io_connect_t = 0

    init() {
        guard MemoryLayout<KeyData>.size == 80 else { return } // kernel ABI size; refuse to talk to SMC if layout drifted
        let svc = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"))
        guard svc != 0 else { return }
        defer { IOObjectRelease(svc) }
        var c: io_connect_t = 0
        if IOServiceOpen(svc, mach_task_self_, 0, &c) == KERN_SUCCESS { conn = c }
    }

    deinit { if conn != 0 { IOServiceClose(conn) } }

    var isAvailable: Bool { conn != 0 }

    private static func fourCC(_ s: String) -> UInt32 { s.utf8.prefix(4).reduce(0) { ($0 << 8) | UInt32($1) } }

    private func call(_ input: inout KeyData) -> KeyData? {
        var output = KeyData()
        var outSize = MemoryLayout<KeyData>.size
        let kr = IOConnectCallStructMethod(conn, 2, &input, MemoryLayout<KeyData>.size, &output, &outSize)
        return (kr == KERN_SUCCESS && output.result == 0) ? output : nil
    }

    private func readRaw(_ key: String) -> (bytes: [UInt8], type: UInt32)? {
        guard conn != 0 else { return nil }
        var info = KeyData()
        info.key = Self.fourCC(key)
        info.data8 = 9 // read key info
        guard let infoOut = call(&info), infoOut.keyInfo.dataSize > 0, infoOut.keyInfo.dataSize <= 32 else { return nil }
        var rd = KeyData()
        rd.key = info.key
        rd.keyInfo.dataSize = infoOut.keyInfo.dataSize
        rd.data8 = 5 // read bytes
        guard let out = call(&rd) else { return nil }
        let n = Int(infoOut.keyInfo.dataSize)
        let bytes = withUnsafeBytes(of: out.bytes) { Array($0.prefix(n)) }
        return (bytes, infoOut.keyInfo.dataType)
    }

    private func float(_ key: String) -> Double? {
        guard let r = readRaw(key), r.type == Self.fourCC("flt "), r.bytes.count == 4 else { return nil }
        let v = Double(Float(bitPattern: UInt32(r.bytes[0]) | UInt32(r.bytes[1]) << 8 | UInt32(r.bytes[2]) << 16 | UInt32(r.bytes[3]) << 24))
        return v.isFinite ? v : nil
    }

    func fans() -> (count: Int?, fans: [StatsSensors.Fan]) {
        guard let n = readRaw("FNum")?.bytes.first else { return (nil, []) }
        var out: [StatsSensors.Fan] = []
        for i in 0..<Int(n) {
            if let rpm = float("F\(i)Ac") {
                out.append(.init(index: i, rpm: rpm, minRPM: float("F\(i)Mn"), maxRPM: float("F\(i)Mx")))
            }
        }
        return (Int(n), out)
    }

    func systemPower() -> Double? {
        guard let w = float("PSTR"), w >= 0, w < 1000 else { return nil }
        return w
    }
}
