import Foundation

public class DanaKitPumpManager: PumpManagerProtocol {
    public static let identifier: String = "danakit"
    public let title: String = "DanaKit"

    let integerFormatter: NumberFormatter = {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.maximumFractionDigits = 0
        return formatter
    }()

    public let capabilities: PumpManagerCapabitilties = .init(
        supportedModels: [
            DanaPump.DanaRSv3.getPumpModel(),
            DanaPump.DanaI.getPumpModel(),
        ],
        canExpire: false,
        actions: []
    )

    public var expiresAt: Date?
    public var activatedAt: Date?

    public var currentModel: PumpModel {
        get { state.pumpModel.getPumpModel() }
        set { state.pumpModel = DanaPump(rawValue: UInt8(newValue.index)) ?? .DanaI }
    }

    public var pumpState: String {
        "Ready"
    }

    public var pumpNotes: String {
        switch state.pumpModel {
        case .DanaI:
            return "Bluetooth name: \(bluetooth.LOCAL_DEVICE_NAME)"
        case .DanaRSv3:
            return "Bluetooth name: \(bluetooth.LOCAL_DEVICE_NAME)\nPin 1: \(DanaKitEncryption.pairingKeys.hexString())\nPin 2: \(DanaKitEncryption.randomPairingKeys.hexString())"
        }
    }

    public var basalState: BasalState {
        if let suspendedSince = state.suspendedSince {
            return .suspended(start: suspendedSince, duration: nil)

        } else if let percentage = state.tempBasalPercentage,
                  let duration = state.tempBasalDuration,
                  let start = state.tempBasalStart
        {
            if start.addingTimeInterval(duration) < Date.now {
                state.tempBasalPercentage = nil
                state.tempBasalStart = nil
                state.tempBasalDuration = nil
                notifyStateUpdate()

                return .active(rate: currentBaseBasalRate)
            }

            let rate = Double(percentage) / 100 * currentBaseBasalRate
            return .tempBasal(rate: rate, start: start, end: start + duration)
        } else {
            return .active(rate: currentBaseBasalRate)
        }
    }

    public var basal: [BasalItem] {
        get { state.basal }
        set {
            state.basal = newValue
            notifyStateUpdate()
        }
    }

    public var bolusProgress: BolusState? {
        guard let progress = state.bolusProgress, let total = state.bolusTotal else {
            return nil
        }

        return BolusState(total: total, progress: progress)
    }

    public var batteryLevel: String? {
        integerFormatter.string(from: state.batteryPercentage as NSNumber)
    }

    public var reservoirLevel: Double {
        state.reservoirLevel
    }

    public var rawState: StateRawValue {
        state.getRaw()
    }

    public var storageDelegate: (any StorageDelegate)?

    private let logger = PumpManagerLogger(subsystem: "com.bastiaanv.danaKit", category: "DanaKitBluetoothManager")
    var state: DanaKitState
    var isRunning: Bool = false

    let bluetooth: DanaKitBluetoothManager
    /// Gives the basal as time passes, while no command does
    private var pumpClock: DispatchSourceTimer?

    /// The queue the pump's state is changed on
    var queue: DispatchQueue {
        bluetooth.link.queue
    }

    public required convenience init(rawValue: StateRawValue, bluetoothManager: PumpBluetoothmanager) {
        self.init(rawValue: rawValue, link: CoreBluetoothPeripheralLink(bluetoothManager))
    }

    /// The pump on another radio than the Mac's own Bluetooth: the command-line simulator's stand-in
    init(rawValue: StateRawValue, link: PeripheralLink) {
        state = DanaKitState(rawValue: rawValue)
        bluetooth = DanaKitBluetoothManager(link: link)

        bluetooth.pumpManagerDelegate = self
    }

    public func startAdvertising() {
        queue.async {
            self.advance()
            self.bluetooth.startAdvertising()
            self.isRunning = true
            self.startClock()
        }
    }

    public func reset() {
        queue.async {
            DanaKitMessages.cancelBolus()
            self.state = DanaKitState(rawValue: [:])
            self.notifyStateUpdate()
        }
    }

    public func stop() {
        queue.async {
            guard self.isRunning else {
                return
            }

            self.bluetooth.stopAdvertising()
            self.isRunning = false
            self.pumpClock?.cancel()
            self.pumpClock = nil
            DanaKitMessages.cancelBolus()

            self.logger.info("DanaKit simulator has been stopped!")
        }
    }

    /// The basal given up to now, at the rate each moment had; a temporary basal that ran out ends. Called before
    /// every command changes the state, and by the clock.
    func advance(to now: Date = Date()) {
        let before = state.delivery.delivered
        state.delivery.advance(to: now, rate: state.deliveryRate(at:))
        state.reservoirLevel = max(0, state.reservoirLevel - (state.delivery.delivered - before))

        if let start = state.tempBasalStart, let duration = state.tempBasalDuration,
           start.addingTimeInterval(duration) <= now
        {
            state.tempBasalPercentage = nil
            state.tempBasalStart = nil
            state.tempBasalDuration = nil
        }
    }

    private func startClock() {
        pumpClock?.cancel()
        let clock = DispatchSource.makeTimerSource(queue: queue)
        clock.schedule(deadline: .now() + 10, repeating: 10)
        clock.setEventHandler { [weak self] in
            guard let self else { return }
            self.advance()
            self.notifyStateUpdate()
        }
        clock.resume()
        pumpClock = clock
    }

    func notifyStateUpdate() {
        storageDelegate?.saveState(DanaKitPumpManager.self, self)
    }

    private var currentBaseBasalRate: Double {
        state.baseRate(at: Date())
    }
}
