// medtrum-mac-sim: the Medtrum patch of the unified pump simulator, without its window, for the Sport Mode Simulator
// rig. It serves the patch to apps in the iOS Simulator through ImpossiBLE, as medtrum-sim does, and takes the same
// command line, so the rig can run either:
//
//   medtrum-mac-sim -transport impossible -socket <path> -api :<port> -state <file> [-fresh] [-model 200|300]
//
// The app version (UnifiedPumpSimulator) serves the same patch on the Mac's own Bluetooth, for a real phone or watch.

import Foundation

setvbuf(stdout, nil, _IOLBF, 0)

func log(_ message: String) {
    let formatter = DateFormatter()
    formatter.dateFormat = "MM/dd HH:mm:ss.SSSSSS"
    print("\(formatter.string(from: Date())) \(message)")
}

// MARK: The command line

var arguments = CommandLine.arguments.dropFirst()
var options: [String: String] = [:]
var fresh = false
while let argument = arguments.popFirst() {
    switch argument {
    case "-fresh":
        fresh = true
    case "-api",
         "-model",
         "-socket",
         "-state",
         "-transport":
        guard let value = arguments.popFirst() else {
            log("\(argument) needs a value")
            exit(2)
        }
        options[argument] = value
    default:
        log("unknown argument \(argument)")
        exit(2)
    }
}

guard options["-transport", default: "impossible"] == "impossible" else {
    log("only -transport impossible: the Mac's own Bluetooth is the UnifiedPumpSimulator app's")
    exit(2)
}

guard let socketPath = options["-socket"], let statePath = options["-state"],
      let api = options["-api"], let port = UInt16(api.split(separator: ":").last ?? "")
else {
    log("usage: medtrum-mac-sim -transport impossible -socket <path> -api :<port> -state <file> [-fresh] [-model 200|300]")
    exit(2)
}

// MARK: The saved state

/// The simulator's own keys beside the patch's, in the same file
enum Saved {
    static let peripheralID = "medtrumMacSim.peripheralID"
    /// What the patch held as it was first seen active, and which patch: `delivered` counts from there
    static let deliveredFrom = "medtrumMacSim.deliveredFrom"
    static let deliveredPatch = "medtrumMacSim.deliveredPatch"
}

var saved: StateRawValue = [:]
if let data = FileManager.default.contents(atPath: statePath),
   let value = try? PropertyListSerialization.propertyList(from: data, format: nil) as? StateRawValue
{
    saved = value
}

let peripheralID = saved[Saved.peripheralID] as? String ?? UUID().uuidString
var deliveredFrom = saved[Saved.deliveredFrom] as? Double
var deliveredPatch = (saved[Saved.deliveredPatch] as? NSNumber)?.uint32Value

final class StateFile: StorageDelegate {
    let path: String
    init(path: String) {
        self.path = path
    }

    func saveState(_: PumpManagerProtocol.Type, _ pumpManager: PumpManagerProtocol) {
        guard let medtrum = pumpManager as? MedtrumKitPumpManager else {
            return
        }
        // On the patch's queue: its state is read where it is written
        trackDelivered(medtrum)
        var raw = medtrum.rawState
        raw[Saved.peripheralID] = peripheralID
        raw[Saved.deliveredFrom] = deliveredFrom
        raw[Saved.deliveredPatch] = deliveredPatch.map { NSNumber(value: $0) }
        do {
            let data = try PropertyListSerialization.data(fromPropertyList: raw, format: .binary, options: 0)
            try data.write(to: URL(fileURLWithPath: path), options: .atomic)
        } catch {
            log("state: not saved: \(error.localizedDescription)")
        }
    }
}

/// `delivered` counts from what the patch held when it was first seen active
func trackDelivered(_ medtrum: MedtrumKitPumpManager) {
    let state = medtrum.state
    guard state.activatedAt != nil else {
        return
    }
    if deliveredPatch != state.patchId || deliveredFrom == nil {
        deliveredPatch = state.patchId
        deliveredFrom = state.insulinLeft()
        log("patch \(state.patchId) active with \(state.insulinLeft()) U: delivered counts from here")
    }
}

// MARK: The patch

let serials: [UInt32] = [0x4A12_D828, 0x52DF_1614]
let modelIndex = options["-model"] == "300" ? 1 : (saved["currentModelIndex"] as? Int ?? 0)

let link: ImpossiblePeripheralLink
do {
    // Medtrum's company id, the base's serial (little-endian), device type and version: what a real base advertises
    var advertised = Data([0x81, 0x47])
    withUnsafeBytes(of: serials[modelIndex].littleEndian) { advertised.append(contentsOf: $0) }
    advertised.append(contentsOf: [0x01, 0x01])
    link = try ImpossiblePeripheralLink(
        socketPath: socketPath,
        peripheralID: peripheralID,
        pumpName: "Medtrum",
        manufacturerData: advertised
    )
} catch {
    log("radio: \(error)")
    exit(1)
}

final class StdoutLog: LoggerObserver {
    var printed = 0
    func logsUpdated(_ lines: [LogLine]) {
        while printed < lines.count {
            let line = lines[printed]
            printed += 1
            print("\(line.submessage) \(line.functionInfo): \(line.message)")
        }
    }
}

PumpManagerLogger.addObserver(StdoutLog())

let pump = MedtrumKitPumpManager(rawValue: saved, link: link)
let stateFile = StateFile(path: statePath)
pump.storageDelegate = stateFile
if options["-model"] != nil {
    pump.currentModel = pump.capabilities.supportedModels[modelIndex]
}

link.queue.async {
    if fresh {
        // A new patch on the base, filled and ready to prime; the base and its Bluetooth identity kept
        pump.reset()
        link.queue.async {
            pump.putNewPatch()
            deliveredFrom = nil
            deliveredPatch = nil
            log("fresh: a new filled patch on base \(String(format: "%08X", serials[modelIndex]))")
        }
    }
    link.queue.async {
        trackDelivered(pump)
        stateFile.saveState(MedtrumKitPumpManager.self, pump)
        pump.startAdvertising()
    }
}

// MARK: The control API

func status() -> [String: Any] {
    let state = pump.state
    let left = state.insulinLeft()
    var body: [String: Any] = [
        "simulator": "unified-pump-simulator, Medtrum (medtrum-mac-sim)",
        "serial": String(format: "%08X", state.serialNumber),
        "model": pump.currentModel.name,
        "patchState": state.patchState.title,
        "patchId": state.patchId,
        "reservoir": left,
        "connected": link.isConnected,
        "statusPushes": link.pushedStatus,
        "responses": link.pushedResponses,
        "newestRecord": state.recordLog.newestWritten,
    ]
    if let activatedAt = state.activatedAt {
        body["activatedAt"] = ISO8601DateFormatter().string(from: activatedAt)
    }
    // As the pod simulator reports it: what the patch has given since it went active
    body["delivered"] = deliveredFrom.map { max(0, (($0 - left) * 100).rounded() / 100) } ?? 0
    return body
}

let control = ControlAPI(port: port) { method, path, query in
    link.queue.sync {
        switch (method, path) {
        case ("GET", "/status"):
            return (200, status())
        case ("POST", "/patch"):
            var did: [String] = []
            if query["new"] == "1" {
                pump.putNewPatch(announce: true)
                did.append("a new filled patch on the base")
            }
            if query["hangup"] == "1" {
                did.append(link.hangUp() ? "the base ended the link" : "no link to end")
            }
            guard !did.isEmpty else {
                return (400, ["error": "POST /patch takes new=1 or hangup=1"])
            }
            log("api: \(did.joined(separator: "; "))")
            return (200, ["done": did, "status": status()])
        default:
            return (404, ["error": "GET /status, POST /patch?new=1|hangup=1"])
        }
    }
}

do {
    try control.start()
} catch {
    log("\(error)")
    exit(1)
}

/// Saved on the way out, as the Go simulators do
var signalSources: [DispatchSourceSignal] = []
for sig in [SIGINT, SIGTERM] {
    signal(sig, SIG_IGN)
    let source = DispatchSource.makeSignalSource(signal: sig, queue: link.queue)
    source.setEventHandler {
        stateFile.saveState(MedtrumKitPumpManager.self, pump)
        log("stopped: state saved")
        exit(0)
    }
    source.resume()
    signalSources.append(source)
}

dispatchMain()
