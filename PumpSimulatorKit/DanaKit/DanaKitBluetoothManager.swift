import CoreBluetooth
import Foundation

class DanaKitBluetoothManager {
    var pumpManagerDelegate: DanaKitPumpManager?
    private let logger = PumpManagerLogger(subsystem: "com.bastiaanv.danaKit", category: "DanaKitBluetoothManager")
    /// The radio: the Mac's own Bluetooth, or a stand-in (`PeripheralLink`)
    let link: PeripheralLink

    let LOCAL_DEVICE_NAME = "VJX00016FI" // "XXX00000XX"
    private let SERVICE_UUID = CBUUID(string: "FFF0")
    private let SUBSCRIPTION_CHAR_UUID = CBUUID(string: "FFF1")
    private let WRITE_CHAR_UUID = CBUUID(string: "FFF2")

    init(link: PeripheralLink) {
        self.link = link
    }

    func startAdvertising() {
        link.events = self
        link.startAdvertising(
            name: LOCAL_DEVICE_NAME,
            service: SERVICE_UUID,
            characteristics: [
                PeripheralLinkCharacteristic(uuid: SUBSCRIPTION_CHAR_UUID, properties: [.indicate, .notify]),
                PeripheralLinkCharacteristic(uuid: WRITE_CHAR_UUID, properties: [.writeWithoutResponse]),
            ]
        )
    }

    func stopAdvertising() {
        link.stopAdvertising()
    }

    /// The pump ends the link, where the radio can. False on a Mac's own Bluetooth.
    func hangUp() -> Bool {
        link.hangUp()
    }

    private var writeParams: DanaKitWriteParams {
        DanaKitWriteParams(link: link, characteristic: SUBSCRIPTION_CHAR_UUID)
    }
}

extension DanaKitBluetoothManager: PeripheralLinkEvents {
    func linkIsReadyForMore() {}
    func linkDidSubscribe(central _: UUID, to _: CBUUID) {}
    func linkDidUnsubscribe(central _: UUID) {
        logger.info("The phone left")
    }

    func linkDidUpdateState(poweredOn: Bool, description: String) {
        logger.info("Radio \(poweredOn ? "on" : "not on"): \(description)")
    }

    func linkDidStartAdvertising(_ error: (any Error)?) {
        if let error = error {
            logger.error("Failed to start advertising: \(error.localizedDescription)")
            return
        }

        logger.info("Dana simulator has started!")
    }

    func linkDidReceiveWrite(_ data: Data, to characteristic: CBUUID) {
        guard characteristic == WRITE_CHAR_UUID else {
            logger.error("Received write on wrong characteristic - UUID: \(characteristic.uuidString)")
            return
        }

        guard let pumpManager = pumpManagerDelegate else {
            logger.error("No pumpManagerDelegate")
            return
        }

        var value = data

        let isEncryptionCommand = value[0] == 0xA5
        if value[0] != 0xA5 {
            value = DanaKitEncryption.decrypt(data: data, state: pumpManager.state)
            logger.debug("Second decryption: \(data.hexString())")
        }

        value = DanaKitEncryption.xorPacketSerialNumber(data: value, deviceName: LOCAL_DEVICE_NAME)
        logger.debug("Received message: \(value.hexString())")

        let expectedCrc = DanaKitEncryption.generateCrc(
            buffer: value.subdata(in: 3 ..< value.count - 4),
            enhancedEncryption: pumpManager.state.pumpModel,
            isEncryptionCommand: isEncryptionCommand
        )

        let actualCrc = UInt16(value[value.count - 4]) << 8 + UInt16(value[value.count - 3])
        guard expectedCrc == actualCrc else {
            logger.error("Crc check failed - actualCrc: \(actualCrc), expectedCrc: \(expectedCrc)")
            return
        }

        let data = value.subdata(in: 3 ..< value.count - 2)
        if isEncryptionCommand {
            processAuthMessage(pumpManager, data)
        } else {
            processMessage(pumpManager, data)
        }
    }
}

extension DanaKitBluetoothManager {
    private func processAuthMessage(_ pumpManager: DanaKitPumpManager, _ data: Data) {
        let model = DanaKitProcessAuthMessage(
            data: data,
            pump: pumpManager.state.pumpModel,
            deviceName: LOCAL_DEVICE_NAME,
            writeParams: writeParams
        )

        switch data[1] {
        case DanaKitMessageType.OPCODE_ENCRYPTION__PUMP_CHECK:
            DanaKitAuthMessages.processPumpCheck(model)
        case DanaKitMessageType.OPCODE_ENCRYPTION__TIME_INFORMATION:
            DanaKitAuthMessages.processTimeInformation(model)
        default:
            logger.warning("Received unknown auth message - opCode: \(data[4])")
            return
        }
    }

    private func processMessage(_ pumpManager: DanaKitPumpManager, _ data: Data) {
        // The basal given up to the command, at the rate before it
        pumpManager.advance()
        let model = DanaKitProcessMessage(
            data: data,
            state: pumpManager.state,
            pumpManager: pumpManager,
            deviceName: LOCAL_DEVICE_NAME,
            writeParams: writeParams
        )

        switch data[1] {
        case DanaKitMessageType.OPCODE_ETC__KEEP_CONNECTION:
            DanaKitMessages.processKeepAlive(model)
        case DanaKitMessageType.OPCODE_REVIEW__INITIAL_SCREEN_INFORMATION:
            DanaKitMessages.processInitialScreenInformation(model)
        case DanaKitMessageType.OPCODE_OPTION__GET_PUMP_TIME:
            DanaKitMessages.processGetTime(model)
        case DanaKitMessageType.OPCODE_OPTION__GET_PUMP_UTC_AND_TIME_ZONE:
            DanaKitMessages.processGetTimeWithUtc(model)
        case DanaKitMessageType.OPCODE_OPTION__SET_PUMP_TIME:
            DanaKitMessages.processSetTime(model)
        case DanaKitMessageType.OPCODE_OPTION__SET_PUMP_UTC_AND_TIME_ZONE:
            DanaKitMessages.processSetTimeWithUtc(model)
        case DanaKitMessageType.OPCODE_OPTION__GET_USER_OPTION:
            DanaKitMessages.processGetUserOptions(model)
        case DanaKitMessageType.OPCODE_OPTION__SET_USER_OPTION:
            DanaKitMessages.processSetUserOptions(model)
        case DanaKitMessageType.OPCODE_REVIEW__SET_HISTORY_UPLOAD_MODE:
            DanaKitMessages.processHistoryMode(model)
        case DanaKitMessageType.OPCODE_REVIEW__ALARM,
             DanaKitMessageType.OPCODE_REVIEW__ALL_HISTORY,
             DanaKitMessageType.OPCODE_REVIEW__BASAL,
             DanaKitMessageType.OPCODE_REVIEW__BLOOD_GLUCOSE,
             DanaKitMessageType.OPCODE_REVIEW__BOLUS,
             DanaKitMessageType.OPCODE_REVIEW__BOLUS_AVG,
             DanaKitMessageType.OPCODE_REVIEW__CARBOHYDRATE,
             DanaKitMessageType.OPCODE_REVIEW__DAILY,
             DanaKitMessageType.OPCODE_REVIEW__PRIME,
             DanaKitMessageType.OPCODE_REVIEW__REFILL,
             DanaKitMessageType.OPCODE_REVIEW__SUSPEND,
             DanaKitMessageType.OPCODE_REVIEW__TEMPORARY:
            DanaKitMessages.processHistory(model)
        case DanaKitMessageType.OPCODE_BASAL__SET_PROFILE_BASAL_RATE:
            DanaKitMessages.processSetProfileRate(model)
        case DanaKitMessageType.OPCODE_BASAL__SET_PROFILE_NUMBER:
            DanaKitMessages.processSetProfileNumber(model)
        case DanaKitMessageType.OPCODE_BASAL__GET_BASAL_RATE:
            DanaKitMessages.processGetBasalRate(model)
        case DanaKitMessageType.OPCODE_BOLUS__GET_STEP_BOLUS_INFORMATION:
            DanaKitMessages.processGetStepBolusInformation(model)
        case DanaKitMessageType.OPCODE_BOLUS__SET_STEP_BOLUS_START:
            DanaKitMessages.processStartBolus(model)
        case DanaKitMessageType.OPCODE_BOLUS__SET_STEP_BOLUS_STOP:
            DanaKitMessages.processStopBolus(model)
        case DanaKitMessageType.OPCODE_BASAL__APS_SET_TEMPORARY_BASAL,
             DanaKitMessageType.OPCODE_BASAL__SET_TEMPORARY_BASAL:
            DanaKitMessages.processTempBasalStart(model)
        case DanaKitMessageType.OPCODE_BASAL__CANCEL_TEMPORARY_BASAL:
            DanaKitMessages.processTempBasalEnd(model)
        case DanaKitMessageType.OPCODE_BASAL__SET_SUSPEND_ON:
            DanaKitMessages.processSuspend(model)
        case DanaKitMessageType.OPCODE_BASAL__SET_SUSPEND_OFF:
            DanaKitMessages.processResume(model)
        default:
            logger.warning("Received unknown message - opCode: \(data[1])")
            return
        }

        pumpManager.notifyStateUpdate()
    }
}

struct DanaKitProcessAuthMessage {
    let data: Data
    let pump: DanaPump
    let deviceName: String
    let writeParams: DanaKitWriteParams
}

struct DanaKitProcessMessage {
    let data: Data
    let state: DanaKitState
    let pumpManager: DanaKitPumpManager
    let deviceName: String
    let writeParams: DanaKitWriteParams
}

enum DanaKitMessages {
    static let logger = PumpManagerLogger(subsystem: "com.bastiaanv.danaKit", category: "DanaKitMessages")
}

enum DanaKitAuthMessages {
    static let logger = PumpManagerLogger(subsystem: "com.bastiaanv.danaKit", category: "DanaAuthMessages")
}
