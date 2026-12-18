// dana-mac-sim: the Dana-i of the unified pump simulator, without its window, for the Sport Mode Simulator rig. It
// serves the pump to apps in the iOS Simulator through ImpossiBLE and takes the pod simulator's command line, so the rig
// can run it in the pod's place:
//
//   dana-mac-sim -transport impossible -socket <path> -api :<port> -state <file> [-fresh] [-basal <U/h>]
//
// A pump with no profile gets a flat -basal (default 1.2 U/h, the rig's schedule in Loop): Loop keeps the
// schedule in the driver and does not write it to the pump at setup; a Dana delivers its own profile.
//
// The app version (UnifiedPumpSimulator) serves the same pump on the Mac's own Bluetooth, for a real phone or watch.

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
         "-basal",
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
    log("usage: dana-mac-sim -transport impossible -socket <path> -api :<port> -state <file> [-fresh] [-basal <U/h>]")
    exit(2)
}

// MARK: The saved state

/// The simulator's own key beside the pump's, in the same file
enum Saved {
    static let peripheralID = "danaMacSim.peripheralID"
}

var saved: StateRawValue = [:]
if let data = FileManager.default.contents(atPath: statePath),
   let value = try? PropertyListSerialization.propertyList(from: data, format: nil) as? StateRawValue
{
    saved = value
}

let peripheralID = saved[Saved.peripheralID] as? String ?? UUID().uuidString

final class StateFile: StorageDelegate {
    let path: String
    init(path: String) {
        self.path = path
    }

    func saveState(_: PumpManagerProtocol.Type, _ pumpManager: PumpManagerProtocol) {
        guard let dana = pumpManager as? DanaKitPumpManager else {
            return
        }
        var raw = dana.rawState
        raw[Saved.peripheralID] = peripheralID
        // Property lists take no nil
        raw = raw.filter { !($0.value is NSNull) }
        do {
            let data = try PropertyListSerialization.data(fromPropertyList: raw, format: .binary, options: 0)
            try data.write(to: URL(fileURLWithPath: path), options: .atomic)
        } catch {
            log("state: not saved: \(error.localizedDescription)")
        }
    }
}

// MARK: The pump

let link: ImpossiblePeripheralLink
do {
    link = try ImpossiblePeripheralLink(
        socketPath: socketPath,
        peripheralID: peripheralID,
        pumpName: "Dana",
        manufacturerData: nil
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

let pump = DanaKitPumpManager(rawValue: fresh ? [:] : saved, link: link)
let stateFile = StateFile(path: statePath)
pump.storageDelegate = stateFile
if fresh {
    log("fresh: a new Dana-i with a full reservoir, nothing given")
}
if pump.state.basal.isEmpty || options["-basal"] != nil {
    let rate = Double(options["-basal"] ?? "") ?? 1.2
    pump.state.basal = (0 ..< 24).map { BasalItem(start: TimeInterval($0 * 3600), rate: rate) }
    log("profile: \(rate) U/h all day")
}

stateFile.saveState(DanaKitPumpManager.self, pump)
pump.startAdvertising()

// MARK: The control API

func status() -> [String: Any] {
    pump.advance()
    let state = pump.state
    var body: [String: Any] = [
        "simulator": "unified-pump-simulator, Dana (dana-mac-sim)",
        "model": pump.currentModel.name,
        "reservoir": (state.reservoirLevel * 100).rounded() / 100,
        "connected": link.isConnected,
        "suspended": state.suspendedSince != nil,
        "todayTotal": (state.delivery.todayTotal * 100).rounded() / 100,
        "records": state.delivery.records(after: nil, codes: nil).count,
    ]
    if let percentage = state.tempBasalPercentage {
        body["tempBasalPercentage"] = percentage
    }
    // As the pod simulator reports it: what the pump has given since it was set up
    body["delivered"] = (state.delivery.delivered * 100).rounded() / 100
    return body
}

let control = ControlAPI(port: port) { method, path, _ in
    link.queue.sync {
        switch (method, path) {
        case ("GET", "/status"):
            return (200, status())
        case ("POST", "/pump"):
            let did = link.hangUp() ? "the pump ended the link" : "no link to end"
            log("api: \(did)")
            return (200, ["done": [did], "status": status()])
        default:
            return (404, ["error": "GET /status, POST /pump (ends the link)"])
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
        pump.advance()
        stateFile.saveState(DanaKitPumpManager.self, pump)
        log("stopped: state saved")
        exit(0)
    }
    source.resume()
    signalSources.append(source)
}

dispatchMain()
