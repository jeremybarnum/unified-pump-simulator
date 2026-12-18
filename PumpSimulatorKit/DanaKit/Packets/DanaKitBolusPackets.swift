import Foundation

extension DanaKitMessages {
    /// The bolus under way: its clock, on the pump's queue
    private static var bolusTimer: DispatchSourceTimer?
    /// What it has given so far, its total and start, for the history record when it ends
    private static var bolusGiven: Double = 0
    private static var bolusStartedAt: Date?
    private weak static var bolusState: DanaKitState?
    private static let supportedBolusVolumes = (1 ... 600).map { Double($0) / 20 }

    static func processStartBolus(_ model: DanaKitProcessMessage) {
        var status: UInt8 = 0x00

        if model.state.suspendedSince != nil {
            logger.warning("[startBolus] Pump is suspended. Ignoring start bolus...")
            status = 0x01
        } else if bolusTimer != nil {
            logger.warning("[startBolus] A bolus is under way. Ignoring start bolus...")
            status = 0x01
        } else {
            logger.info("Starting bolus!")

            let amount = UInt16(model.data[2]) | UInt16(model.data[3]) << 8
            let speed = BolusSpeed(rawValue: model.data[4]) ?? .speed12

            scheduleBolus(amount: amount, speed: speed, model)
        }

        let message = DanaKitEncryption.encrypt(
            data: Data([status]),
            type: DanaKitMessageType.TYPE_RESPONSE,
            opCode: DanaKitMessageType.OPCODE_BOLUS__SET_STEP_BOLUS_START,
            state: model.state,
            isEncryptionCommand: false,
            deviceName: model.deviceName
        )
        DanaKitWriter.write(message, model.writeParams)
        logger.info("Processed Bolus start message!")
    }

    static func processStopBolus(_ model: DanaKitProcessMessage) {
        var status: UInt8 = 0x00

        if bolusTimer != nil {
            endBolus()
        } else {
            status = 0x01
        }

        let message = DanaKitEncryption.encrypt(
            data: Data([status]),
            type: DanaKitMessageType.TYPE_RESPONSE,
            opCode: DanaKitMessageType.OPCODE_BOLUS__SET_STEP_BOLUS_STOP,
            state: model.state,
            isEncryptionCommand: false,
            deviceName: model.deviceName
        )
        DanaKitWriter.write(message, model.writeParams)
        logger.info("Processed Bolus stop message!")
    }

    /// A reset or stop of the simulator: the bolus ends where it is
    static func cancelBolus() {
        if bolusTimer != nil {
            endBolus()
        }
    }

    /// The bolus ends with what it gave: booked in the history as given
    private static func endBolus() {
        bolusTimer?.cancel()
        bolusTimer = nil
        if let state = bolusState, let startedAt = bolusStartedAt {
            state.delivery.recordBolus(
                units: bolusGiven,
                startedAt: startedAt,
                duration: Date.now.timeIntervalSince(startedAt)
            )
            state.bolusTotal = nil
            state.bolusProgress = nil
        }
        bolusStartedAt = nil
        bolusState = nil
        bolusGiven = 0
    }

    private static func scheduleBolus(amount: UInt16, speed: BolusSpeed, _ model: DanaKitProcessMessage) {
        let total = Double(amount) / 100
        let startTime = Date.now
        let endTime = startTime.addingTimeInterval(speed.getDuration(amount: amount))

        model.state.bolusTotal = total
        bolusGiven = 0
        bolusStartedAt = startTime
        bolusState = model.state
        model.pumpManager.notifyStateUpdate()

        let timer = DispatchSource.makeTimerSource(queue: model.pumpManager.queue)
        timer.schedule(deadline: .now() + 1, repeating: 1)
        timer.setEventHandler {
            let progress = min(1, Date.now.timeIntervalSince(startTime) / endTime.timeIntervalSince(startTime))
            let given = progress >= 1 ? total : roundToSupportedBolusVolume(progress * total)
            if given > bolusGiven {
                model.state.delivery.bolusDelivered(given - bolusGiven)
                model.state.reservoirLevel = max(0, model.state.reservoirLevel - (given - bolusGiven))
                bolusGiven = given
            }

            if progress >= 1 {
                endBolus()
                model.pumpManager.notifyStateUpdate()

                let message = DanaKitEncryption.encrypt(
                    data: Data([UInt8(amount & 0xFF), UInt8(amount >> 8)]),
                    type: DanaKitMessageType.TYPE_NOTIFY,
                    opCode: DanaKitMessageType.OPCODE_NOTIFY__DELIVERY_COMPLETE,
                    state: model.state,
                    isEncryptionCommand: false,
                    deviceName: model.deviceName
                )
                DanaKitWriter.write(message, model.writeParams)
                logger.info("Bolus completed!")
            } else {
                model.state.bolusProgress = given
                model.pumpManager.notifyStateUpdate()

                let progressUnits = UInt16((given * 100).rounded())
                let message = DanaKitEncryption.encrypt(
                    data: Data([UInt8(progressUnits & 0xFF), UInt8(progressUnits >> 8)]),
                    type: DanaKitMessageType.TYPE_NOTIFY,
                    opCode: DanaKitMessageType.OPCODE_NOTIFY__DELIVERY_RATE_DISPLAY,
                    state: model.state,
                    isEncryptionCommand: false,
                    deviceName: model.deviceName
                )
                DanaKitWriter.write(message, model.writeParams)
                logger.info("Bolus notify - amount: \(given)")
            }
        }
        timer.resume()
        bolusTimer = timer
    }

    private static func roundToSupportedBolusVolume(_ amount: Double) -> Double {
        supportedBolusVolumes.last(where: { $0 <= amount }) ?? 0
    }
}
