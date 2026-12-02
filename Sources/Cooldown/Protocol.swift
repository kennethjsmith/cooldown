import CoreBluetooth
import Foundation

/// Dab Rite GO wire protocol, decoded from the IR Sync app (com.irconnect.app 1.0.3) and confirmed on a
/// TD5322A / firmware V3.1.2 unit. See README.md for the full write-up.
///
/// Service FF00. FF01 notifies device -> host, FF02 takes host -> device writes.
/// Every frame ends in 0D 0A, and its checksum byte is the sum of all other bytes, & 0xFF.
///  * Temperature (7 bytes, ~2 Hz):  FE FD hi lo chk 0D 0A      big-endian whole degrees C; 0 = no reading ("LO")
///  * Settings (18 bytes):           hdr cmd tc led lo md hi ap dunk chk 0D 0A
///      hdr EE ED host->device, FE FD device->host; cmd A0 query, A5 set; temps are big-endian u16.
enum DabProtocol {
    static let advertisedName = "Dab Rite GO BLE"
    static let service = CBUUID(string: "FF00")
    static let notifyChar = CBUUID(string: "FF01")
    static let writeChar = CBUUID(string: "FF02")
    static let deviceInfoService = CBUUID(string: "180A")
    static let modelChar = CBUUID(string: "2A24")
    static let firmwareChar = CBUUID(string: "2A28")

    static let cmdQuery: UInt8 = 0xA0
    static let cmdSet: UInt8 = 0xA5

    static func checksum(_ bytes: [UInt8], skipping index: Int) -> UInt8 {
        var sum = 0
        for (i, b) in bytes.enumerated() where i != index { sum += Int(b) }
        return UInt8(sum & 0xFF)
    }

    static func queryMessage() -> Data {
        var m = [UInt8](repeating: 0, count: 18)
        m[0] = 0xEE; m[1] = 0xED; m[2] = cmdQuery
        m[16] = 0x0D; m[17] = 0x0A
        m[15] = checksum(m, skipping: 15)
        return Data(m)
    }

    static func setMessage(_ s: DeviceSettings) -> Data {
        var m = [UInt8](repeating: 0, count: 18)
        m[0] = 0xEE; m[1] = 0xED; m[2] = cmdSet
        m[3] = s.ledSwitch   // byte 3 = LED/sound options, byte 4 = °F + active preset (IR Sync buildSetMessage)
        m[4] = s.tempClass
        for (i, t) in s.temperatureList.enumerated() {
            let v = UInt16(max(0, min(999, t)))
            m[5 + 2 * i] = UInt8(v >> 8)
            m[6 + 2 * i] = UInt8(v & 0xFF)
        }
        m[16] = 0x0D; m[17] = 0x0A
        m[15] = checksum(m, skipping: 15)
        return Data(m)
    }

    enum Frame: Equatable {
        case temperature(celsius: Int)
        case settings(command: UInt8, DeviceSettings)
    }

    /// Reassembles frames from FF01 notifications, which may split a frame or carry several back to back.
    struct Parser {
        private var buffer: [UInt8] = []

        mutating func feed(_ data: Data) -> [Frame] {
            buffer.append(contentsOf: data)
            var frames: [Frame] = []
            while true {
                // Resync on the FE FD header.
                while buffer.count >= 2, !(buffer[0] == 0xFE && buffer[1] == 0xFD) { buffer.removeFirst() }
                if buffer.count == 1, buffer[0] != 0xFE { buffer.removeAll() }
                guard buffer.count >= 7 else { break }
                let isSettings = buffer[2] == cmdQuery || buffer[2] == cmdSet  // temp high byte is never >= 0x04
                let length = isSettings ? 18 : 7
                guard buffer.count >= length else {
                    if buffer.count > 64 { buffer.removeFirst() }  // never wait forever on junk
                    break
                }
                let f = Array(buffer[0..<length])
                let ok = f[length - 2] == 0x0D && f[length - 1] == 0x0A
                    && checksum(f, skipping: length - 3) == f[length - 3]
                if !ok { buffer.removeFirst(); continue }
                buffer.removeFirst(length)
                if isSettings {
                    frames.append(.settings(command: f[2], DeviceSettings(frame: f)))
                } else {
                    frames.append(.temperature(celsius: Int(f[2]) << 8 | Int(f[3])))
                }
            }
            return frames
        }

        mutating func reset() { buffer.removeAll() }
    }
}

enum Preset: Int, CaseIterable, Identifiable {
    case lo = 0, md = 1, hi = 2, ap = 3
    var id: Int { rawValue }
    var label: String {
        switch self {
        case .lo: return "Low"
        case .md: return "Medium"
        case .hi: return "High"
        case .ap: return "App (AP)"
        }
    }
}

/// The two settings bytes plus five preset temperatures, kept raw so unknown bits round-trip untouched.
struct DeviceSettings: Equatable, Codable {
    var tempClass: UInt8
    var ledSwitch: UInt8
    var lo: Int, md: Int, hi: Int, ap: Int, dunk: Int

    /// Factory defaults from the IR Sync app.
    static let factory = DeviceSettings(tempClass: 0x81, ledSwitch: 0xF7, lo: 500, md: 540, hi: 580, ap: 550, dunk: 250)

    init(tempClass: UInt8, ledSwitch: UInt8, lo: Int, md: Int, hi: Int, ap: Int, dunk: Int) {
        self.tempClass = tempClass; self.ledSwitch = ledSwitch
        self.lo = lo; self.md = md; self.hi = hi; self.ap = ap; self.dunk = dunk
    }

    init(frame f: [UInt8]) {
        func u16(_ i: Int) -> Int { Int(f[i]) << 8 | Int(f[i + 1]) }
        self.init(tempClass: f[4], ledSwitch: f[3], lo: u16(5), md: u16(7), hi: u16(9), ap: u16(11), dunk: u16(13))
    }

    var temperatureList: [Int] { [lo, md, hi, ap, dunk] }

    private func bit(_ byte: UInt8, _ mask: UInt8) -> Bool { byte & mask == mask }
    private static func set(_ byte: inout UInt8, _ mask: UInt8, _ on: Bool) {
        if on { byte |= mask } else { byte &= ~mask }
    }

    var activePreset: Preset {
        get { Preset(rawValue: Int(tempClass & 0x03)) ?? .lo }
        set { tempClass = (tempClass & ~0x03) | UInt8(newValue.rawValue) }
    }
    /// "OLED Temp Scale": the screen shows °F when set. Preset temperatures are stored in this unit.
    var fahrenheitFlag: Bool {
        get { bit(tempClass, 0x80) }
        set { Self.set(&tempClass, 0x80, newValue) }
    }
    // Names follow the GO's settings screen in IR Sync (its code calls bits 0-1 "laser").
    /// "LED Guide Light": the coloured ring (red/yellow/green/blue around the dab temp). Off shows purple.
    var guideLight: Bool { get { bit(ledSwitch, 0x01) } set { Self.set(&ledSwitch, 0x01, newValue) } }
    /// Guide light at 100 % (else 50 %).
    var guideLightFull: Bool { get { bit(ledSwitch, 0x02) } set { Self.set(&ledSwitch, 0x02, newValue) } }
    /// "Light Alerts".
    var lightAlerts: Bool { get { bit(ledSwitch, 0x04) } set { Self.set(&ledSwitch, 0x04, newValue) } }
    var dunkAlarm: Bool { get { bit(ledSwitch, 0x30) } set { Self.set(&ledSwitch, 0x30, newValue) } }
    var screenNormalOrientation: Bool { get { bit(ledSwitch, 0x40) } set { Self.set(&ledSwitch, 0x40, newValue) } }
    /// "Sound Alerts".
    var beep: Bool { get { bit(ledSwitch, 0x80) } set { Self.set(&ledSwitch, 0x80, newValue) } }

    func temperature(for p: Preset) -> Int {
        switch p { case .lo: return lo; case .md: return md; case .hi: return hi; case .ap: return ap }
    }
}

enum Temp {
    static func f(fromC c: Double) -> Double { c * 9 / 5 + 32 }
    static func c(fromF f: Double) -> Double { (f - 32) * 5 / 9 }
}
