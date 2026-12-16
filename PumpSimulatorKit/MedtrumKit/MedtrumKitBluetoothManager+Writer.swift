import CoreBluetooth
import Foundation

enum ResponseStatus: UInt16 {
    case ok = 0x0000
    case invalidState = 0x0008

    case stateUpdate = 0xFFFF
}

extension MedtrumKitBluetoothManager {
    public struct WriteResponseParam {
        let responseCode: UInt8
        let messageId: UInt8
        let characteristic: CBUUID
    }

    func writeResponse(data: Data, status: ResponseStatus, _ params: WriteResponseParam) {
        if status != .stateUpdate {
            lastAnswer = (params.responseCode, status)
        } else if pumpManagerDelegate?.patchFaults.current.isStatusGap == true {
            // A status gap: the patch sends no notification, it answers - a Synchronize too
            logger.warning("[FAULT] Status gap: notification not sent: \(data.hexString())")
            return
        }

        let messages = encodePacket(data, status: status, params.responseCode, params.messageId)

        // The answer to a command a fault is armed for may be held back or dropped, and a status the command pushes
        // with it
        if status == .stateUpdate ? holdBackStatus(data, params) : holdBackAnswer(messages, status: status, params) {
            return
        }

        enqueue(messages, params)
    }

    func enqueue(_ messages: [Data], _ params: WriteResponseParam) {
        guard !isLinkSilent else {
            logger.warning("[FAULT] Link silent, not sent: \(messages.map { $0.hexString() }.joined(separator: " "))")
            return
        }

        // No phone: nothing is kept for one that connects later
        guard !subscriptions.isEmpty else {
            logger.info("No phone subscribed, not sent: \(messages.map { $0.hexString() }.joined(separator: " "))")
            return
        }

        for message in messages {
            writeQueue.append((message, params.characteristic))
        }

        linkIsReadyForMore()
    }

    private func encodePacket(_ data: Data, status: ResponseStatus, _ responseCode: UInt8, _ messageId: UInt8) -> [Data] {
        if status == .stateUpdate {
            return [data]
        }

        let data = status.rawValue.toData() + data
        var header = Data([
            UInt8(data.count + 5),
            responseCode,
            messageId,
            0, // pkgIndex
        ])

        let tmp = header + data
        let totalCommand = tmp + Crc8.calculate(tmp)

        if (totalCommand.count - header.count) <= 15 {
            let output = totalCommand + Data([0])
            return [output]
        }

        // We need to split up the command in multiple packages
        var packages: [Data] = []

        var pkgIndex: UInt8 = 1
        var remainingCommand = totalCommand.subdata(in: 4 ..< totalCommand.count)

        while remainingCommand.count > 15 {
            header[3] = pkgIndex

            let tmp2 = header + remainingCommand.subdata(in: 0 ..< 15)
            packages.append(tmp2 + Crc8.calculate(tmp2))

            remainingCommand = remainingCommand.subdata(in: 15 ..< remainingCommand.count)
            pkgIndex = UInt8(pkgIndex + 1)
        }

        header[3] = pkgIndex
        let tmp3 = header + remainingCommand

        packages.append(tmp3 + Crc8.calculate(tmp3))
        return packages
    }
}
