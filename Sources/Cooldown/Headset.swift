import Foundation
import IOKit.hid

/// Whether a wireless headset behind a USB base station is actually switched on.
///
/// The base station is a USB sound card that stays connected, so to the Mac's audio system the output looks
/// the same with the headset on or off, and a cue played to it goes nowhere. The SteelSeries Arctis Nova Elite
/// base also has a vendor HID channel that answers a status query (06 B0) with the headset's link state, and
/// sends a report of its own when something changes. Only that model is asked: the query was worked out on it.
final class HeadsetLink {
    static let shared = HeadsetLink()

    /// Called on the main thread when a headset turns on or off.
    var onChange: (() -> Void)?

    private let manager = IOHIDManagerCreate(kCFAllocatorDefault, 0)
    private var device: IOHIDDevice?
    private var product = ""
    private var off: Bool?
    private let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: 64)
    private var timer: Timer?
    private var queryPending = false

    private init() {}

    /// True only when the output with this name is a headset known to be switched off.
    func isOff(outputNamed name: String) -> Bool {
        off == true && !product.isEmpty && name == product
    }

    func start() {
        let match: [String: Any] = [kIOHIDVendorIDKey: 0x1038, kIOHIDProductIDKey: 0x2244, kIOHIDPrimaryUsagePageKey: 0xFFC0]
        IOHIDManagerSetDeviceMatching(manager, match as CFDictionary)
        let me = Unmanaged.passUnretained(self).toOpaque()
        IOHIDManagerRegisterDeviceMatchingCallback(manager, { ctx, _, _, dev in
            Unmanaged<HeadsetLink>.fromOpaque(ctx!).takeUnretainedValue().attach(dev)
        }, me)
        IOHIDManagerRegisterDeviceRemovalCallback(manager, { ctx, _, _, dev in
            Unmanaged<HeadsetLink>.fromOpaque(ctx!).takeUnretainedValue().detach(dev)
        }, me)
        IOHIDManagerScheduleWithRunLoop(manager, CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue)
        IOHIDManagerOpen(manager, IOOptionBits(kIOHIDOptionsTypeNone))
        // The base reports changes itself; this is only a backstop.
        timer = Timer.scheduledTimer(withTimeInterval: 15, repeats: true) { [weak self] _ in self?.query() }
    }

    private func attach(_ dev: IOHIDDevice) {
        guard device == nil, IOHIDDeviceOpen(dev, IOOptionBits(kIOHIDOptionsTypeNone)) == kIOReturnSuccess else { return }
        device = dev
        product = IOHIDDeviceGetProperty(dev, kIOHIDProductKey as CFString) as? String ?? ""
        IOHIDDeviceRegisterInputReportCallback(dev, buffer, 64, { ctx, _, _, _, _, report, length in
            let bytes = Array(UnsafeBufferPointer(start: report, count: length))
            Unmanaged<HeadsetLink>.fromOpaque(ctx!).takeUnretainedValue().received(bytes)
        }, Unmanaged.passUnretained(self).toOpaque())
        Log.write("headset base found: \(product)")
        query()
    }

    private func detach(_ dev: IOHIDDevice) {
        guard dev == device else { return }
        device = nil
        set(nil)
    }

    private func query() {
        guard let device else { return }
        var out = [UInt8](repeating: 0, count: 64)
        out[0] = 0x06
        out[1] = 0xB0
        IOHIDDeviceSetReport(device, kIOHIDReportTypeOutput, 0, out, out.count)
    }

    private func received(_ r: [UInt8]) {
        guard r.count >= 16, r[1] == 0xB0 else {
            // Something changed on the headset (power, a button): ask where things stand, once it has settled.
            guard !queryPending else { return }
            queryPending = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
                self?.queryPending = false
                self?.query()
            }
            return
        }
        // Byte 15 of the status: 01 = no headset on the link, 08 = connected.
        switch r[15] {
        case 0x01: set(true)
        case 0x08: set(false)
        default: break
        }
    }

    private func set(_ value: Bool?) {
        guard value != off else { return }
        off = value
        Log.write("headset \(product): \(value == nil ? "base unplugged" : (value == true ? "switched off" : "on"))")
        onChange?()
    }
}
