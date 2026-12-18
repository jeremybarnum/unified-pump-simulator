import Foundation

extension DanaKitMessages {
    static func processHistoryMode(_ model: DanaKitProcessMessage) {
        logger.info("Toggle history upload to \(model.data[2] == 0x01 ? "ON" : "OFF")")
        model.state.historyUploadMode = model.data[2] == 0x01

        let message = DanaKitEncryption.encrypt(
            data: Data([0x00]),
            type: DanaKitMessageType.TYPE_RESPONSE,
            opCode: DanaKitMessageType.OPCODE_REVIEW__SET_HISTORY_UPLOAD_MODE,
            state: model.state,
            isEncryptionCommand: false,
            deviceName: model.deviceName
        )
        DanaKitWriter.write(message, model.writeParams)
        logger.info("Processed history upload mode message!")
    }

    static func processHistory(_ model: DanaKitProcessMessage) {
        // From when: 6 bytes of date and time; 00 01 01 asks for everything
        var from: Date?
        if model.data.count >= 8, !(model.data[2] == 0 && model.data[3] == 1 && model.data[4] == 1) {
            var calendar = Calendar(identifier: .gregorian)
            let usingUtc = model.state.pumpModel == .DanaI
            calendar.timeZone = usingUtc ? TimeZone(identifier: "UTC")! : TimeZone.current
            from = calendar.date(from: DateComponents(
                year: 2000 + Int(model.data[2]), month: Int(model.data[3]), day: Int(model.data[4]),
                hour: Int(model.data[5]), minute: Int(model.data[6]), second: Int(model.data[7])
            ))
        }

        let codes: Set<UInt8>?
        switch model.data[1] {
        case DanaKitMessageType.OPCODE_REVIEW__ALL_HISTORY: codes = nil
        case DanaKitMessageType.OPCODE_REVIEW__BOLUS: codes = [DanaKitHistoryRecord.bolus]
        case DanaKitMessageType.OPCODE_REVIEW__DAILY: codes = [DanaKitHistoryRecord.daily]
        case DanaKitMessageType.OPCODE_REVIEW__SUSPEND: codes = [DanaKitHistoryRecord.suspend]
        default: codes = []
        }

        let records = model.state.delivery.records(after: from, codes: codes)
        for record in records {
            let message = DanaKitEncryption.encrypt(
                data: record.bytes(usingUtc: model.state.pumpModel == .DanaI),
                type: DanaKitMessageType.TYPE_RESPONSE,
                opCode: model.data[1],
                state: model.state,
                isEncryptionCommand: false,
                deviceName: model.deviceName
            )
            DanaKitWriter.write(message, model.writeParams)
        }
        logger.info("History: \(records.count) record(s) after \(from.map { "\($0)" } ?? "the start")")

        // Upload complete!
        let message = DanaKitEncryption.encrypt(
            data: Data([0x00, 0x00, 0x00]),
            type: DanaKitMessageType.TYPE_RESPONSE,
            opCode: model.data[1],
            state: model.state,
            isEncryptionCommand: false,
            deviceName: model.deviceName
        )
        DanaKitWriter.write(message, model.writeParams)
        logger.info("Processed history upload message!")
    }
}
