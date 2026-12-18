import Foundation

/// The basal schedule as the driver sets and reads it (24 hourly rates), and the bolus step information
extension DanaKitMessages {
    private static func respond(_ content: [UInt8], _ model: DanaKitProcessMessage) {
        let message = DanaKitEncryption.encrypt(
            data: Data(content),
            type: DanaKitMessageType.TYPE_RESPONSE,
            opCode: model.data[1],
            state: model.state,
            isEncryptionCommand: false,
            deviceName: model.deviceName
        )
        DanaKitWriter.write(message, model.writeParams)
    }

    static func processSetProfileRate(_ model: DanaKitProcessMessage) {
        // Profile number, then 24 rates × 100, low byte first
        guard model.data.count >= 2 + 49 else {
            respond([0x01], model)
            return
        }
        model.state.basal = (0 ..< 24).map { hour in
            let low = UInt16(model.data[3 + hour * 2]), high = UInt16(model.data[4 + hour * 2])
            return BasalItem(start: TimeInterval(hour * 3600), rate: Double(low | high << 8) / 100)
        }
        logger.info("Basal schedule set: \(model.state.basal.map(\.rate))")
        respond([0x00], model)
    }

    static func processSetProfileNumber(_ model: DanaKitProcessMessage) {
        respond([0x00], model)
    }

    static func processGetBasalRate(_ model: DanaKitProcessMessage) {
        // Max basal × 100, step × 100, then the 24 rates × 100, low byte first
        let maxBasal: UInt16 = 3000
        var content: [UInt8] = [UInt8(maxBasal & 0xFF), UInt8(maxBasal >> 8), 1]
        for hour in 0 ..< 24 {
            let rate = UInt16((model.state.baseRate(
                at: Calendar.current.startOfDay(for: Date())
                    .addingTimeInterval(TimeInterval(hour * 3600))
            ) * 100).rounded())
            content.append(contentsOf: [UInt8(rate & 0xFF), UInt8(rate >> 8)])
        }
        respond(content, model)
    }

    static func processGetStepBolusInformation(_ model: DanaKitProcessMessage) {
        // Status, bolus type, initial amount, last bolus hour and minute, last amount, max bolus, step (× 100)
        let last = model.state.delivery.records(after: nil, codes: [DanaKitHistoryRecord.bolus]).last
        let lastAmount = last?.value ?? 0
        let lastTime = last.map { Calendar.current.dateComponents([.hour, .minute], from: $0.date) }
        let maxBolus: UInt16 = 4000
        respond([
            0x00, 0x00, 0x00, 0x00,
            UInt8(lastTime?.hour ?? 0), UInt8(lastTime?.minute ?? 0),
            UInt8(lastAmount & 0xFF), UInt8(lastAmount >> 8),
            UInt8(maxBolus & 0xFF), UInt8(maxBolus >> 8),
            5,
        ], model)
    }
}
