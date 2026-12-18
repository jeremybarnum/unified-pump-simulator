import CoreBluetooth
import Foundation

enum DanaKitWriter {
    static let logger = PumpManagerLogger(subsystem: "com.bastiaanv.danaKit", category: "DanaKitWriter")

    static func write(_ data: Data, _ params: DanaKitWriteParams) {
        guard params.link.subscriberCount(of: params.characteristic) > 0 else {
            logger.error("Cannot write value to device -> No subscribed centrals...")
            return
        }

        if !params.link.notify(data, on: params.characteristic) {
            logger.error("Cannot write value to device -> the radio took nothing")
        }
    }
}

struct DanaKitWriteParams {
    let link: PeripheralLink
    let characteristic: CBUUID
}
