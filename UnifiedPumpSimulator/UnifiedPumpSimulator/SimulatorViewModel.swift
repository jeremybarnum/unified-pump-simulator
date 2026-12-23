import Combine
import IOKit
import IOKit.pwr_mgt
import PumpSimulatorKit
import SwiftUI

class SimulatorViewModel: ObservableObject {
    @Published var logLines: [LogLine] = []
    @Published var simulatorRunning = false
    @Published var supportedPumpModels: [PumpModel] = []
    @Published var currentPump: PumpModel
    @Published var currentPumpIndex: Int = 0 {
        didSet {
            if let selectedPump = supportedPumpModels.first(where: { $0.index == currentPumpIndex }) {
                DispatchQueue.main.async {
                    self.currentPump = selectedPump
                    self.pumpManager.currentModel = selectedPump
                    self.pumpNotes = self.pumpManager.pumpNotes
                }
            }
        }
    }

    @Published var reservoirLevel: String = "0"
    @Published var basalState: String = ""
    @Published var basalIcon: String = "play.fill"
    @Published var activatedAt: String? = nil
    @Published var batteryLevel: String = ""
    @Published var pumpNotes: String = ""
    @Published var pumpState: String = ""
    @Published var bolusProgress: BolusState? = nil
    @Published var pumpManagerAction: [PumpManagerActions] = []
    @Published var pumpManagerSliders: [PumpManagerSlider] = []

    private var assertionID: IOPMAssertionID = 0
    private var sleepDisabled = false

    let integerFormatter: NumberFormatter = {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.maximumFractionDigits = 0
        return formatter
    }()

    let basalFormatter: NumberFormatter = {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.maximumFractionDigits = 2
        formatter.minimumFractionDigits = 2
        return formatter
    }()

    let timeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.timeStyle = .medium
        return formatter
    }()

    let dateSmallFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.timeStyle = .short
        formatter.dateStyle = .short
        return formatter
    }()

    /// `PUMP_AUTOSTART` in the app's environment names the pump, by its title, to show and start at launch.
    static let pumpToStartAtLaunch = ProcessInfo.processInfo.environment["PUMP_AUTOSTART"]
    private static var startedAtLaunch = false

    let storage = Storage()
    var pumpManager: PumpManagerProtocol

    init(pumpManager: PumpManagerProtocol) {
        self.pumpManager = pumpManager

        supportedPumpModels = pumpManager.capabilities.supportedModels
        pumpManagerAction = pumpManager.capabilities.actions
        pumpManagerSliders = pumpManager.capabilities.sliders
        currentPump = pumpManager.currentModel
        currentPumpIndex = currentPump.index

        self.pumpManager.storageDelegate = self
        PumpManagerLogger.addObserver(self)

        updateState(pumpManager: pumpManager)

        Timer.scheduledTimer(withTimeInterval: TimeInterval(30), repeats: true) { _ in
            self.updateState(pumpManager: pumpManager)
        }
    }

    func startIfAskedAtLaunch() {
        guard pumpManager.title == Self.pumpToStartAtLaunch, !Self.startedAtLaunch else {
            return
        }
        Self.startedAtLaunch = true
        startSimulator()
    }

    func startSimulator() {
        pumpManager.startAdvertising()
        simulatorRunning = true

        // Disable screen sleep
        if !sleepDisabled {
            sleepDisabled = IOPMAssertionCreateWithName(
                kIOPMAssertionTypeNoDisplaySleep as CFString,
                IOPMAssertionLevel(kIOPMAssertionLevelOn),
                "Disable screen sleep" as CFString,
                &assertionID
            ) == kIOReturnSuccess
        }
    }

    func stopSimulator() {
        pumpManager.stop()
        simulatorRunning = false

        // Release the sleep lock
        if sleepDisabled {
            IOPMAssertionRelease(assertionID)
            sleepDisabled = false
        }
    }

    func resetSimulator() {
        pumpManager.reset()
        simulatorRunning = false
    }
}

extension SimulatorViewModel: StorageDelegate {
    func saveState(
        _ pumpManagerType: any PumpSimulatorKit.PumpManagerProtocol.Type,
        _ pumpManager: any PumpSimulatorKit.PumpManagerProtocol
    ) {
        storage.saveState(pumpManagerType, pumpManager)
        updateState(pumpManager: pumpManager)
    }

    func updateState(pumpManager: any PumpManagerProtocol) {
        DispatchQueue.main.async {
            self.pumpNotes = self.pumpManager.pumpNotes
            self.pumpState = self.pumpManager.pumpState
            self.reservoirLevel = self.integerFormatter.string(from: pumpManager.reservoirLevel as NSNumber) ?? "0"
            self.bolusProgress = self.pumpManager.bolusProgress

            if let activatedAt = self.pumpManager.activatedAt {
                self.activatedAt = self.dateSmallFormatter.string(from: activatedAt)
            } else {
                self.activatedAt = nil
            }

            if let battery = pumpManager.batteryLevel {
                self.batteryLevel = battery
            } else {
                self.batteryLevel = ""
            }

            switch pumpManager.basalState {
            case let .suspended(start, duration):
                self.basalIcon = "pause.fill"

                if let duration {
                    let timeLeft = start.addingTimeInterval(duration).timeIntervalSinceNow
                    let formatted = Duration(secondsComponent: Int64(timeLeft), attosecondsComponent: 0)
                        .formatted(.time(pattern: .hourMinute))
                    self.basalState = "Suspended - remaining: \(formatted)h"
                } else {
                    self.basalState = "Suspended - since: \(self.timeFormatter.string(from: start))"
                }
            case let .tempBasal(rate, _, _):
                self.basalIcon = "bolt.fill"
                self.basalState = "Temp basal - rate: \(self.basalFormatter.string(from: rate as NSNumber) ?? "0") U/hr"
            case let .active(rate):
                self.basalIcon = "play.fill"
                self.basalState = "Active - rate: \(self.basalFormatter.string(from: rate as NSNumber) ?? "0") U/hr"
            @unknown default:
                break
            }
        }
    }
}

extension SimulatorViewModel: LoggerObserver {
    func logsUpdated(_ lines: [PumpSimulatorKit.LogLine]) {
        DispatchQueue.main.async {
            self.logLines = lines.reversed()
        }
    }
}
