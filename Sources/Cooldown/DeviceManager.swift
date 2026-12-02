import CoreBluetooth
import Foundation

/// Owns the Bluetooth link to the Dab Rite GO: finds it, keeps reconnecting, streams temperatures,
/// and runs query/set commands one at a time (each waits for the device's echo, with retries).
final class DeviceManager: NSObject, ObservableObject {
    enum Status: Equatable {
        case starting, bluetoothOff, unauthorized, searching, connecting, connected
    }

    @Published private(set) var status: Status = .starting {
        didSet { if status != oldValue { Log.write("status: \(status)") } }
    }
    /// Latest temperature in whole °C; nil while the GO reports no reading (its screen shows LO).
    @Published private(set) var tempC: Int?
    @Published private(set) var lastFrameAt: Date?
    @Published private(set) var settings: DeviceSettings?
    @Published private(set) var model: String?
    @Published private(set) var firmware: String?
    @Published private(set) var busy = false
    @Published private(set) var lastError: String?

    /// Called on every temperature frame (main thread).
    var onSample: ((Date, Int?) -> Void)?
    /// Called when the Bluetooth link drops (main thread).
    var onLinkLost: (() -> Void)?
    /// Called whenever settings are read from the device.
    var onSettings: ((DeviceSettings) -> Void)?

    private var central: CBCentralManager!
    private var peripheral: CBPeripheral?
    private var notifyChar: CBCharacteristic?
    private var writeChar: CBCharacteristic?
    private var parser = DabProtocol.Parser()
    private var writeParser = DabProtocol.Parser()
    private var keepaliveTimer: Timer?

    private struct Command {
        let data: Data
        let command: UInt8
        var attemptsLeft: Int
        let timeout: TimeInterval
        let completion: (DeviceSettings?) -> Void
    }
    private var queue: [Command] = []
    private var inFlight: Command?
    private var commandTimer: Timer?

    private let savedIDKey = "deviceIdentifier"

    /// Demo mode (`--demo`): a recorded session plays as if a GO were connected. No Bluetooth is used.
    static let demoRequested = CommandLine.arguments.contains("--demo")
    private(set) var isDemo = false
    /// True while the demo fast-forwards to its start point (alerts are skipped meanwhile).
    private(set) var demoPreloading = false
    private var demoTimer: Timer?
    /// The demo recording is starting over (a new session begins).
    var onDemoRestart: (() -> Void)?

    override init() {
        super.init()
        if !Self.demoRequested { central = CBCentralManager(delegate: self, queue: nil) }
    }

    /// Plays `csv` (time,temp_c,… as written by tools/session.py) in real time, looping, after jumping
    /// `skip` seconds in (the skipped part is fed instantly with back-dated times so the trace is full).
    func startDemo(csv: URL, skip: TimeInterval = 0) {
        let fmt = DateFormatter()
        fmt.locale = Locale(identifier: "en_US_POSIX")
        fmt.dateFormat = "yyyy-MM-dd'T'HH:mm:ss.SSS"
        guard let text = try? String(contentsOf: csv, encoding: .utf8) else { Log.write("demo: can't read \(csv.path)"); return }
        var rows: [(t: TimeInterval, c: Int)] = []
        var t0: Date?
        for line in text.split(whereSeparator: \.isNewline).dropFirst() {
            let cols = line.split(separator: ",")
            guard cols.count >= 2, let d = fmt.date(from: String(cols[0])), let c = Int(cols[1]) else { continue }
            t0 = t0 ?? d
            rows.append((d.timeIntervalSince(t0!), c))
        }
        guard let end = rows.last?.t else { return }
        isDemo = true
        model = "Demo"
        firmware = "recorded session"
        settings = DeviceSettings.factory
        status = .connected
        var index = 0
        var started = Date().addingTimeInterval(-skip)
        demoPreloading = true
        let emit = { [weak self] (date: Date, c: Int) in
            guard let self else { return }
            self.lastFrameAt = date
            self.tempC = c == 0 ? nil : c
            self.onSample?(date, self.tempC)
        }
        while index < rows.count, rows[index].t < skip {
            emit(started.addingTimeInterval(rows[index].t), rows[index].c)
            index += 1
        }
        demoPreloading = false
        demoTimer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { _ in
            let now = Date()
            let elapsed = now.timeIntervalSince(started)
            while index < rows.count, rows[index].t <= elapsed {
                emit(now, rows[index].c)
                index += 1
            }
            if elapsed > end + 8 {  // loop after a short pause
                index = 0
                started = now
                self.onDemoRestart?()
            }
        }
    }

    var isConnected: Bool { status == .connected }

    /// True when a fresh reading arrived in the last few seconds.
    var hasLiveReading: Bool {
        guard let t = lastFrameAt, tempC != nil else { return false }
        return Date().timeIntervalSince(t) < 4
    }

    // MARK: Commands

    func refreshSettings(completion: ((DeviceSettings?) -> Void)? = nil) {
        if isDemo { completion?(settings); return }
        enqueue(DabProtocol.queryMessage(), command: DabProtocol.cmdQuery, attempts: 5, timeout: 0.8) {
            completion?($0)
        }
    }

    /// Writes all settings; completes with true once the device echoes exactly what was sent.
    func write(_ new: DeviceSettings, completion: ((Bool) -> Void)? = nil) {
        if isDemo {
            settings = new
            onSettings?(new)
            completion?(true)
            return
        }
        let data = DabProtocol.setMessage(new)
        enqueue(data, command: DabProtocol.cmdSet, attempts: 3, timeout: 2.0) { [weak self] echoed in
            guard let echoed else {
                Log.write("settings write: no reply")
                self?.lastError = "The GO didn't answer the settings write."
                completion?(false)
                return
            }
            if echoed == new {
                Log.write("settings write confirmed")
                self?.lastError = nil
            } else {
                Log.write(String(format: "settings write stored with changes: sent options 0x%02X unit/preset 0x%02X, GO kept 0x%02X 0x%02X",
                                 new.ledSwitch, new.tempClass, echoed.ledSwitch, echoed.tempClass))
                self?.lastError = "Saved, but the GO changed some values."
            }
            completion?(true)  // the GO answered and stored something; `settings` holds what it kept
        }
    }

    func forgetDevice() {
        guard !isDemo else { return }
        UserDefaults.standard.removeObject(forKey: savedIDKey)
        if let p = peripheral { central.cancelPeripheralConnection(p) }
        peripheral = nil
        startScanning()
    }

    private func enqueue(_ data: Data, command: UInt8, attempts: Int, timeout: TimeInterval,
                         completion: @escaping (DeviceSettings?) -> Void) {
        guard isConnected else { completion(nil); return }
        queue.append(Command(data: data, command: command, attemptsLeft: attempts, timeout: timeout, completion: completion))
        pump()
    }

    private func pump() {
        guard inFlight == nil, !queue.isEmpty else {
            busy = inFlight != nil || !queue.isEmpty
            return
        }
        inFlight = queue.removeFirst()
        busy = true
        transmit()
    }

    private func transmit() {
        guard var cmd = inFlight, let p = peripheral, let ch = writeChar else { finish(with: nil); return }
        cmd.attemptsLeft -= 1
        inFlight = cmd
        let type: CBCharacteristicWriteType = ch.properties.contains(.write) ? .withResponse : .withoutResponse
        p.writeValue(cmd.data, for: ch, type: type)
        Log.write("TX \(cmd.data.hex) (attempts left \(cmd.attemptsLeft))")
        commandTimer?.invalidate()
        commandTimer = Timer.scheduledTimer(withTimeInterval: cmd.timeout, repeats: false) { [weak self] _ in
            guard let self, let c = self.inFlight else { return }
            if c.attemptsLeft > 0 { self.transmit() } else { Log.write("no reply to command"); self.finish(with: nil) }
        }
    }

    private func finish(with result: DeviceSettings?) {
        commandTimer?.invalidate()
        commandTimer = nil
        let done = inFlight
        inFlight = nil
        done?.completion(result)
        pump()
    }

    private func failAllCommands() {
        commandTimer?.invalidate()
        let all = (inFlight.map { [$0] } ?? []) + queue
        inFlight = nil
        queue.removeAll()
        busy = false
        all.forEach { $0.completion(nil) }
    }

    // MARK: Connection housekeeping

    private func startScanning() {
        guard central.state == .poweredOn, !central.isScanning else { return }
        central.scanForPeripherals(withServices: nil, options: [CBCentralManagerScanOptionAllowDuplicatesKey: false])
    }

    private func connect(_ p: CBPeripheral) {
        if peripheral !== p { peripheral = p }
        p.delegate = self
        // Status stays "searching": this request never times out and only completes when the GO next
        // advertises (pairing mode), so it isn't really "connecting" yet. didConnect moves us on.
        central.connect(p, options: nil)
    }

    private func resetLink() {
        keepaliveTimer?.invalidate()
        keepaliveTimer = nil
        notifyChar = nil
        writeChar = nil
        parser.reset()
        writeParser.reset()
        tempC = nil
        failAllCommands()
    }
}

extension DeviceManager: CBCentralManagerDelegate {
    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        switch central.state {
        case .poweredOn:
            status = .searching
            if let s = UserDefaults.standard.string(forKey: savedIDKey), let id = UUID(uuidString: s),
               let known = central.retrievePeripherals(withIdentifiers: [id]).first {
                connect(known)
            }
            startScanning()
        case .unauthorized:
            status = .unauthorized
            resetLink()
        default:
            status = .bluetoothOff
            resetLink()
        }
    }

    func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
                        advertisementData: [String: Any], rssi RSSI: NSNumber) {
        let name = advertisementData[CBAdvertisementDataLocalNameKey] as? String ?? peripheral.name
        guard name == DabProtocol.advertisedName else { return }
        Log.write("discovered \(peripheral.identifier) rssi \(RSSI)")
        if status == .connected, self.peripheral?.identifier == peripheral.identifier { return }
        connect(peripheral)
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        Log.write("connected \(peripheral.identifier)")
        UserDefaults.standard.set(peripheral.identifier.uuidString, forKey: savedIDKey)
        central.stopScan()
        status = .connecting
        parser.reset()
        peripheral.discoverServices([DabProtocol.service, DabProtocol.deviceInfoService])
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        status = .searching
        startScanning()
        connect(peripheral)
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        Log.write("disconnected: \(error?.localizedDescription ?? "no error")")
        resetLink()
        status = .searching
        lastFrameAt = nil
        onLinkLost?()
        startScanning()
        connect(peripheral)  // pending reconnect
    }
}

extension DeviceManager: CBPeripheralDelegate {
    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        for s in peripheral.services ?? [] {
            if s.uuid == DabProtocol.service {
                peripheral.discoverCharacteristics([DabProtocol.notifyChar, DabProtocol.writeChar], for: s)
            } else if s.uuid == DabProtocol.deviceInfoService {
                peripheral.discoverCharacteristics([DabProtocol.modelChar, DabProtocol.firmwareChar], for: s)
            }
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        for ch in service.characteristics ?? [] {
            switch ch.uuid {
            case DabProtocol.notifyChar:
                notifyChar = ch
                peripheral.setNotifyValue(true, for: ch)
            case DabProtocol.writeChar:
                writeChar = ch
                if ch.properties.contains(.notify) { peripheral.setNotifyValue(true, for: ch) }
            case DabProtocol.modelChar, DabProtocol.firmwareChar:
                peripheral.readValue(for: ch)
            default:
                break
            }
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic, error: Error?) {
        guard characteristic.uuid == DabProtocol.notifyChar, characteristic.isNotifying, status != .connected else { return }
        status = .connected
        lastError = nil
        // The app waits 1 s after connecting before its first query; the GO ignores earlier ones.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in
            self?.refreshSettings()
        }
        keepaliveTimer?.invalidate()
        keepaliveTimer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            guard let self, self.isConnected, !self.busy else { return }
            self.refreshSettings()
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        guard let data = characteristic.value else { return }
        switch characteristic.uuid {
        case DabProtocol.modelChar:
            model = String(data: data, encoding: .utf8)
        case DabProtocol.firmwareChar:
            firmware = String(data: data, encoding: .utf8)
        case DabProtocol.notifyChar:
            for frame in parser.feed(data) { handle(frame) }
        case DabProtocol.writeChar:  // the GO has never been seen to notify here; parse separately just in case
            for frame in writeParser.feed(data) { handle(frame) }
        default:
            break
        }
    }

    private func handle(_ frame: DabProtocol.Frame) {
        switch frame {
        case .temperature(let c):
            let now = Date()
            lastFrameAt = now
            tempC = c == 0 ? nil : c
            onSample?(now, tempC)
        case .settings(let command, let s):
            Log.write(String(format: "settings %@: options(led) 0x%02X unit/preset(tc) 0x%02X lo %d md %d hi %d ap %d dunk %d · sound alerts %@, preset %@",
                             command == DabProtocol.cmdSet ? "SET" : "QUERY", s.ledSwitch, s.tempClass, s.lo, s.md, s.hi, s.ap, s.dunk,
                             s.beep ? "on" : "OFF", s.activePreset.label))
            settings = s
            onSettings?(s)
            if let c = inFlight, c.command == command { finish(with: s) }
        }
    }
}
