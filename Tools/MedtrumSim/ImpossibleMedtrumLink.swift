import CoreBluetooth
import Foundation

/// The base served to an app in the iOS Simulator through ImpossiBLE, the Simulator's Bluetooth stand-in:
/// newline-delimited JSON on a Unix socket, the provider's end, behind the Sport Mode rig's impossible-mux. A port of
/// `medtrum-sim/radio.go` (jeremybarnum/medtrum-sim). One app at a time, as ImpossiBLE's own app.
final class ImpossibleMedtrumLink: MedtrumLink {
    let queue = DispatchQueue(label: "medtrum-mac-sim.link")
    weak var events: MedtrumLinkEvents?

    /// The peripheral identifier the app sees
    let peripheralID: String
    /// Medtrum's company id, the base's serial (little-endian), device type and version - what a real base advertises.
    /// A Mac's own Bluetooth cannot advertise it; MedtrumKit then assumes one of two serials.
    let manufacturerData: Data

    // On `queue`
    private var name = "MT"
    private var serviceUUID: CBUUID?
    private var characteristics: [CBUUID: MedtrumLinkCharacteristic] = [:]
    private var isAdvertising = false
    private var client: Client?
    private var isScanning = false
    private(set) var isConnected = false
    private var notifying: Set<CBUUID> = []
    /// The phone as a central: one identity for as long as the app stays attached
    private var central = UUID()
    private var delayedConnect: DispatchWorkItem?
    private(set) var pushedStatus = 0
    private(set) var pushedResponses = 0
    private var statusCharacteristic: CBUUID?

    init(socketPath: String, peripheralID: String, serial: UInt32) throws {
        self.peripheralID = peripheralID
        var data = Data([0x81, 0x47])
        withUnsafeBytes(of: serial.littleEndian) { data.append(contentsOf: $0) }
        data.append(contentsOf: [0x01, 0x01])
        manufacturerData = data
        try listen(on: socketPath)
    }

    // MARK: MedtrumLink

    func startAdvertising(name: String, service: CBUUID, characteristics specs: [MedtrumLinkCharacteristic]) {
        self.name = name
        serviceUUID = service
        characteristics = Dictionary(uniqueKeysWithValues: specs.map { ($0.uuid, $0) })
        // The characteristic that carries no writes is the status one
        statusCharacteristic = specs.first { !$0.properties.contains(.write) }?.uuid
        isAdvertising = true
        events?.linkDidStartAdvertising(nil)
        discovered()
    }

    func stopAdvertising() {
        isAdvertising = false
    }

    func notify(_ value: Data, on uuid: CBUUID) -> Bool {
        guard let client, isConnected, notifying.contains(uuid) else {
            return false
        }

        if uuid == statusCharacteristic {
            pushedStatus += 1
        } else {
            pushedResponses += 1
        }
        client.send([
            "type": "didUpdateValue", "id": peripheralID, "characteristicId": characteristicID(uuid),
            "value": value.base64EncodedString(), "error": "",
        ])
        return true
    }

    func subscriberCount(of uuid: CBUUID) -> Int {
        client != nil && isConnected && notifying.contains(uuid) ? 1 : 0
    }

    func maximumNotifyLength(of _: CBUUID) -> Int? {
        nil
    }

    func hangUp() -> Bool {
        disconnect(client, by: "base")
        return true
    }

    // MARK: The socket

    private final class Client {
        let fd: Int32
        var bundle = "?"
        private let lock = NSLock()
        private var isClosed = false

        init(fd: Int32) {
            self.fd = fd
        }

        func send(_ message: [String: Any]) {
            guard let json = try? JSONSerialization.data(withJSONObject: message) else {
                log("radio: encoding \(message["type"] ?? "?") failed")
                return
            }
            let line = json + Data([0x0A])
            lock.lock()
            defer { lock.unlock() }
            guard !isClosed else {
                return
            }
            line.withUnsafeBytes { buffer in
                var offset = 0
                while offset < buffer.count {
                    let n = Darwin.write(fd, buffer.baseAddress! + offset, buffer.count - offset)
                    if n <= 0 {
                        log("radio: send \(message["type"] ?? "?"): \(String(cString: strerror(errno)))")
                        return
                    }
                    offset += n
                }
            }
        }

        func close() {
            lock.lock()
            let was = isClosed
            isClosed = true
            lock.unlock()
            if !was {
                Darwin.close(fd)
            }
        }
    }

    private func listen(on path: String) throws {
        // Another provider on the socket: refuse, as the Go simulators do
        let probe = socket(AF_UNIX, SOCK_STREAM, 0)
        if Self.connect(probe, to: path) == 0 {
            Darwin.close(probe)
            throw SimulatorError("\(path) is served by another provider; stop it first")
        }
        Darwin.close(probe)
        unlink(path)

        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        var address = Self.address(path)
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        guard bound == 0, Darwin.listen(fd, 4) == 0 else {
            throw SimulatorError("cannot listen on \(path): \(String(cString: strerror(errno)))")
        }
        log("radio: serving the iOS Simulator on \(path) as peripheral \(peripheralID)")

        Thread.detachNewThread { [weak self] in
            while true {
                let clientFD = accept(fd, nil, nil)
                guard clientFD >= 0 else {
                    log("radio: accept: \(String(cString: strerror(errno)))")
                    exit(1)
                }
                let client = Client(fd: clientFD)
                Thread.detachNewThread { self?.serve(client) }
            }
        }
    }

    private static func address(_ path: String) -> sockaddr_un {
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &address.sun_path) { buffer in
            let bytes = Array(path.utf8.prefix(buffer.count - 1))
            buffer.copyBytes(from: bytes)
            buffer[bytes.count] = 0
        }
        return address
    }

    private static func connect(_ fd: Int32, to path: String) -> Int32 {
        var address = address(path)
        return withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
    }

    /// Reads the app's messages, a line each, and handles them on the queue
    private func serve(_ client: Client) {
        var pending = Data()
        var chunk = [UInt8](repeating: 0, count: 64 * 1024)
        while true {
            let n = read(client.fd, &chunk, chunk.count)
            if n <= 0 {
                break
            }
            pending.append(contentsOf: chunk[0 ..< n])
            while let newline = pending.firstIndex(of: 0x0A) {
                let line = pending[pending.startIndex ..< newline]
                pending = pending[(newline + 1)...]
                guard !line.isEmpty,
                      let message = try? JSONSerialization.jsonObject(with: line) as? [String: Any]
                else {
                    if !line.isEmpty {
                        log("radio: bad message")
                    }
                    continue
                }
                queue.async { self.handle(client, message) }
            }
        }
        queue.async { self.drop(client) }
    }

    // MARK: The app's messages, on the queue

    private func serviceID() -> String {
        peripheralID + ":" + (serviceUUID?.uuidString ?? "")
    }

    private func characteristicID(_ uuid: CBUUID) -> String {
        serviceID() + ":" + uuid.uuidString
    }

    private func characteristic(forID id: String) -> CBUUID? {
        characteristics.keys.first { characteristicID($0) == id }
    }

    private func handle(_ client: Client, _ message: [String: Any]) {
        let type = message["type"] as? String ?? ""
        if type == "hello" {
            client.bundle = message["bundleId"] as? String ?? "?"
            log("radio: \(client.bundle) (ImpossiBLE \(message["clientVersion"] ?? "?"), pid \(message["pid"] ?? "?")) attached")
            if let old = self.client, old !== client {
                old.send([
                    "type": "connectionRejected", "code": "clientBusy",
                    "message": "another app connected to the Medtrum simulator",
                ])
                drop(old)
            }
            self.client = client
            central = UUID()
            return
        }
        guard client === self.client else {
            return
        }

        let id = message["id"] as? String ?? ""
        switch type {
        case "scan":
            isScanning = true
            discovered()
        case "stopScan":
            isScanning = false
        case "connect":
            guard id == peripheralID, isAdvertising else {
                client.send(["type": "didFailConnect", "id": id, "error": "unknown peripheral"])
                return
            }
            delayedConnect?.cancel()
            delayedConnect = nil
            let options = message["options"] as? [String: Any]
            let delay = options?["kCBConnectOptionStartDelay"] as? Double ?? 0
            if delay > 0, !isConnected {
                log("radio: holding the app's connect for its \(Int(delay)) s start delay")
                let work = DispatchWorkItem { [weak self] in self?.connect(client) }
                delayedConnect = work
                queue.asyncAfter(deadline: .now() + delay, execute: work)
                return
            }
            connect(client)
        case "cancel":
            delayedConnect?.cancel()
            delayedConnect = nil
            disconnect(client, by: "app")
        case "discoverServices":
            client.send([
                "type": "didDiscoverServices", "id": id, "error": "",
                "services": [["id": serviceID(), "uuid": serviceUUID?.uuidString ?? "", "primary": true]],
            ])
        case "discoverCharacteristics":
            let requested = message["serviceId"] as? String ?? ""
            let found: [[String: Any]] = requested == serviceID()
                ? characteristics.values.map {
                    ["id": characteristicID($0.uuid), "uuid": $0.uuid.uuidString, "properties": $0.properties.rawValue]
                }
                : []
            client.send([
                "type": "didDiscoverCharacteristics", "id": id, "serviceId": requested,
                "characteristics": found, "error": "",
            ])
        case "discoverDescriptors":
            client.send([
                "type": "didDiscoverDescriptors", "id": id,
                "characteristicId": message["characteristicId"] as? String ?? "", "descriptors": [], "error": "",
            ])
        case "discoverIncludedServices":
            client.send([
                "type": "didDiscoverIncludedServices", "id": id,
                "serviceId": message["serviceId"] as? String ?? "", "includedServices": [], "error": "",
            ])
        case "read":
            client.send([
                "type": "didUpdateValue", "id": id,
                "characteristicId": message["characteristicId"] as? String ?? "", "value": "", "error": "",
            ])
        case "write":
            write(client, message)
        case "setNotify":
            setNotify(client, message)
        case "readRSSI":
            client.send(["type": "didReadRSSI", "id": id, "rssi": -60, "error": ""])
        case "registerForConnectionEvents", "clearMockConfiguration":
            break
        case "setMockConfiguration":
            client.send([
                "type": "didSetMockConfiguration", "ok": false,
                "error": "the Medtrum simulator serves its own base and takes no mock configuration",
            ])
        case "openL2CAP":
            client.send([
                "type": "didOpenL2CAP", "id": id, "channelId": "", "psm": message["psm"] ?? 0,
                "error": "the base has no L2CAP channels",
            ])
        default:
            break
        }
    }

    private func connect(_ client: Client) {
        guard client === self.client else {
            return
        }
        delayedConnect = nil
        if !isConnected {
            isConnected = true
            notifying = []
            log("radio: ** connected")
        }
        client.send(["type": "didConnect", "id": peripheralID])
    }

    /// The advertisement, to a scanning app while the base has no connection
    private func discovered() {
        guard let client, isScanning, !isConnected, isAdvertising else {
            return
        }
        client.send([
            "type": "didDiscover", "id": peripheralID, "name": name, "rssi": -60,
            "adv": [
                "kCBAdvDataLocalName": name,
                "kCBAdvDataIsConnectable": true,
                "kCBAdvDataManufacturerData": manufacturerData.base64EncodedString(),
            ],
        ])
    }

    private func write(_ client: Client, _ message: [String: Any]) {
        let id = message["id"] as? String ?? ""
        let characteristicId = message["characteristicId"] as? String ?? ""
        let data = (message["value"] as? String).flatMap { Data(base64Encoded: $0) }
        let uuid = characteristic(forID: characteristicId)
        var error = ""
        if data == nil {
            error = "bad value"
        } else if uuid == nil || characteristics[uuid!]?.properties.contains(.write) != true {
            error = "unknown characteristic"
        } else if !isConnected {
            error = "not connected"
        }
        // With response: acknowledged at once, ahead of what the base answers
        if (message["writeType"] as? Int ?? 0) == 0 {
            client.send(["type": "didWriteValue", "id": id, "characteristicId": characteristicId, "error": error])
        }
        guard error.isEmpty, let data, let uuid else {
            return
        }
        events?.linkDidReceiveWrite(data, to: uuid)
    }

    private func setNotify(_ client: Client, _ message: [String: Any]) {
        let id = message["id"] as? String ?? ""
        let characteristicId = message["characteristicId"] as? String ?? ""
        let enabled = (message["enabled"] as? Bool) ?? ((message["enabled"] as? Int).map { $0 != 0 } ?? false)
        let uuid = characteristic(forID: characteristicId)
        var error = ""
        if uuid == nil {
            error = "unknown characteristic"
        } else if !isConnected {
            error = "not connected"
        }
        client.send([
            "type": "didUpdateNotification", "id": id, "characteristicId": characteristicId,
            "enabled": error.isEmpty ? enabled : false, "error": error,
        ])
        guard error.isEmpty, let uuid else {
            return
        }
        if enabled {
            notifying.insert(uuid)
            events?.linkDidSubscribe(central: central, to: uuid)
        } else if notifying.remove(uuid) != nil {
            events?.linkDidUnsubscribe(central: central)
        }
    }

    private func disconnect(_ client: Client?, by whom: String) {
        let was = isConnected && client != nil && client === self.client
        if was {
            isConnected = false
        }
        client?.send([
            "type": "didDisconnect", "id": peripheralID, "error": "",
            "timestamp": Date().timeIntervalSinceReferenceDate, "isReconnecting": false,
        ])
        if was {
            log("radio: ** disconnected by the \(whom)")
            unsubscribeAll()
            discovered()
        }
    }

    /// The app is gone: its socket closed
    private func drop(_ client: Client) {
        if client === self.client {
            self.client = nil
            isScanning = false
            delayedConnect?.cancel()
            delayedConnect = nil
            if isConnected {
                isConnected = false
                log("radio: the apps went away")
                unsubscribeAll()
            }
        }
        client.close()
    }

    /// The link ended: the phone is unsubscribed from all, as CoreBluetooth reports a central that went away
    private func unsubscribeAll() {
        let was = !notifying.isEmpty
        notifying = []
        if was {
            events?.linkDidUnsubscribe(central: central)
        }
    }
}

struct SimulatorError: Error, CustomStringConvertible {
    let description: String
    init(_ description: String) {
        self.description = description
    }
}
