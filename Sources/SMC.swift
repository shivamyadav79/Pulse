import IOKit
import Foundation

/// Minimal reader for the Apple System Management Controller (Intel Macs).
/// Reading needs no privileges. Struct layout matches AppleSMC's SMCParamStruct (80 bytes).
final class SMC {
    static let shared = SMC()

    private struct Version { var major: UInt8 = 0, minor: UInt8 = 0, build: UInt8 = 0, reserved: UInt8 = 0, release: UInt16 = 0 }
    private struct PLimit { var version: UInt16 = 0, length: UInt16 = 0, cpuPLimit: UInt32 = 0, gpuPLimit: UInt32 = 0, memPLimit: UInt32 = 0 }
    private struct KeyInfo { var dataSize: UInt32 = 0, dataType: UInt32 = 0, dataAttributes: UInt8 = 0 }
    private struct Param {
        var key: UInt32 = 0
        var vers = Version()
        var pLimit = PLimit()
        var keyInfo = KeyInfo()
        var padding: UInt16 = 0
        var result: UInt8 = 0
        var status: UInt8 = 0
        var data8: UInt8 = 0
        var data32: UInt32 = 0
        var bytes: (UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
                    UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8) =
            (0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0)
    }

    private var conn: io_connect_t = 0
    private var infoCache: [UInt32: KeyInfo] = [:]
    private(set) var available = false

    private init() {
        let svc = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"))
        guard svc != 0 else { return }
        defer { IOObjectRelease(svc) }
        available = IOServiceOpen(svc, mach_task_self_, 0, &conn) == kIOReturnSuccess
    }

    private static func fourCC(_ s: String) -> UInt32 { s.utf8.reduce(0) { $0 << 8 | UInt32($1) } }

    private func call(_ input: inout Param) -> Param? {
        var output = Param()
        var outSize = MemoryLayout<Param>.stride
        let r = IOConnectCallStructMethod(conn, 2, &input, MemoryLayout<Param>.stride, &output, &outSize)
        return r == kIOReturnSuccess && output.result == 0 ? output : nil
    }

    /// Returns the value as a Double, decoding the common SMC numeric types.
    func read(_ key: String) -> Double? {
        guard available, key.utf8.count == 4 else { return nil }
        let k = Self.fourCC(key)
        var info = infoCache[k]
        if info == nil {
            var p = Param(); p.key = k; p.data8 = 9 // kSMCGetKeyInfo
            guard let o = call(&p) else { return nil }
            info = o.keyInfo; infoCache[k] = o.keyInfo
        }
        guard let ki = info, ki.dataSize > 0 else { return nil }
        var p = Param(); p.key = k; p.keyInfo.dataSize = ki.dataSize; p.data8 = 5 // kSMCReadKey
        guard let o = call(&p) else { return nil }
        let b = withUnsafeBytes(of: o.bytes) { Array($0.prefix(Int(ki.dataSize))) }
        switch ki.dataType {
        case Self.fourCC("sp78") where b.count >= 2: return Double(Int16(bitPattern: UInt16(b[0]) << 8 | UInt16(b[1]))) / 256
        case Self.fourCC("fpe2") where b.count >= 2: return Double(UInt16(b[0]) << 8 | UInt16(b[1])) / 4
        case Self.fourCC("flt ") where b.count >= 4:
            return Double(Float(bitPattern: UInt32(b[0]) | UInt32(b[1]) << 8 | UInt32(b[2]) << 16 | UInt32(b[3]) << 24))
        case Self.fourCC("ui8 "): return Double(b[0])
        case Self.fourCC("ui16") where b.count >= 2: return Double(UInt16(b[0]) << 8 | UInt16(b[1]))
        case Self.fourCC("ui32") where b.count >= 4: return Double(UInt32(b[0]) << 24 | UInt32(b[1]) << 16 | UInt32(b[2]) << 8 | UInt32(b[3]))
        default: return nil
        }
    }
}
