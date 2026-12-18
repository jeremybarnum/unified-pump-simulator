import CoreBluetooth
import Foundation

/// The radio a simulated pump speaks through: the Mac's own Bluetooth (`CoreBluetoothPeripheralLink`), or a stand-in,
/// such as the iOS Simulator's Bluetooth stand-in that the command-line simulators serve (`Tools/Shared`).
/// Everything it reports arrives on `queue`, the queue the pump's state is changed on.
protocol PeripheralLink: AnyObject {
    var queue: DispatchQueue { get }
    var events: PeripheralLinkEvents? { get set }

    /// Advertise as `name`, serving `service` with `characteristics`
    func startAdvertising(name: String, service: CBUUID, characteristics: [PeripheralLinkCharacteristic])
    func stopAdvertising()

    /// Sends `value` as a notification on `characteristic` to the phones subscribed to it. False: not now - the radio
    /// is full and `linkIsReadyForMore` follows - or nobody is subscribed (`subscriberCount`).
    func notify(_ value: Data, on characteristic: CBUUID) -> Bool

    /// How many phones are subscribed to `characteristic`
    func subscriberCount(of characteristic: CBUUID) -> Int

    /// The longest notification the subscribed phones take at once, nil if not known
    func maximumNotifyLength(of characteristic: CBUUID) -> Int?

    /// The base ends the link. False if the radio cannot: a Mac's own Bluetooth cannot drop a central.
    func hangUp() -> Bool
}

struct PeripheralLinkCharacteristic {
    let uuid: CBUUID
    let properties: CBCharacteristicProperties
}

protocol PeripheralLinkEvents: AnyObject {
    func linkDidStartAdvertising(_ error: (any Error)?)
    /// A phone wrote `data` to `characteristic`
    func linkDidReceiveWrite(_ data: Data, to characteristic: CBUUID)
    func linkDidSubscribe(central: UUID, to characteristic: CBUUID)
    func linkDidUnsubscribe(central: UUID)
    /// Room again after a `notify` that returned false
    func linkIsReadyForMore()
    /// Below powered on, every phone has been disconnected - whether or not each was reported unsubscribed
    func linkDidUpdateState(poweredOn: Bool, description: String)
}

/// The Mac's own Bluetooth, as a peripheral
final class CoreBluetoothPeripheralLink: PeripheralLink {
    let pumpBluetoothManager: PumpBluetoothmanager
    weak var events: PeripheralLinkEvents?
    private var characteristics: [CBUUID: CBMutableCharacteristic] = [:]

    var queue: DispatchQueue {
        pumpBluetoothManager.managerQueue
    }

    init(_ pumpBluetoothManager: PumpBluetoothmanager) {
        self.pumpBluetoothManager = pumpBluetoothManager
    }

    func startAdvertising(name: String, service uuid: CBUUID, characteristics specs: [PeripheralLinkCharacteristic]) {
        pumpBluetoothManager.bluetoothManagerDelegate = self

        // Made once and kept: the same characteristics each time the service is added again
        for spec in specs where characteristics[spec.uuid] == nil {
            characteristics[spec.uuid] = CBMutableCharacteristic(
                type: spec.uuid,
                properties: spec.properties,
                value: nil,
                permissions: .writeable
            )
        }

        let service = CBMutableService(type: uuid, primary: true)
        service.characteristics = specs.compactMap { characteristics[$0.uuid] }

        pumpBluetoothManager.startAdvertising(
            services: [service],
            advertisingData: [
                CBAdvertisementDataLocalNameKey: name,
                CBAdvertisementDataServiceUUIDsKey: [],
            ]
        )
    }

    func stopAdvertising() {
        pumpBluetoothManager.stopAdvertising()
    }

    func notify(_ value: Data, on uuid: CBUUID) -> Bool {
        guard let characteristic = characteristics[uuid],
              let centrals = characteristic.subscribedCentrals, !centrals.isEmpty,
              let peripheralManager = pumpBluetoothManager.peripheralManager
        else {
            return false
        }

        return peripheralManager.updateValue(value, for: characteristic, onSubscribedCentrals: centrals)
    }

    func subscriberCount(of uuid: CBUUID) -> Int {
        characteristics[uuid]?.subscribedCentrals?.count ?? 0
    }

    func maximumNotifyLength(of uuid: CBUUID) -> Int? {
        characteristics[uuid]?.subscribedCentrals?.map(\.maximumUpdateValueLength).min()
    }

    func hangUp() -> Bool {
        false
    }
}

extension CoreBluetoothPeripheralLink: BluetoothManagerDelegate {
    func didStartAdvertising(_ error: (any Error)?) {
        events?.linkDidStartAdvertising(error)
    }

    func didReceiveWrite(_ peripheral: CBPeripheralManager, characteristic: CBCharacteristic, data: Data, request: CBATTRequest) {
        events?.linkDidReceiveWrite(data, to: characteristic.uuid)
        peripheral.respond(to: request, withResult: .success)
    }

    func didReceiveSubscribe(central: CBCentral, to characteristic: CBCharacteristic, peripheralManager _: CBPeripheralManager) {
        events?.linkDidSubscribe(central: central.identifier, to: characteristic.uuid)
    }

    func didUnsubscribe(central: CBCentral) {
        events?.linkDidUnsubscribe(central: central.identifier)
    }

    func readyForNextMessage(_: CBPeripheralManager) {
        events?.linkIsReadyForMore()
    }

    func didUpdateState(_ state: CBManagerState) {
        events?.linkDidUpdateState(poweredOn: state == .poweredOn, description: "state \(state.rawValue)")
    }
}
