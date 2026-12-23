import PumpSimulatorKit
import SwiftData
import SwiftUI

struct Managers: Identifiable {
    let id = UUID()
    var icon: String
    var manager: PumpManagerProtocol
}

@main struct UnifiedPumpSimulatorApp: App {
    private let managers: [Managers]
    init() {
        let storage = Storage()
        let bluetooth = PumpBluetoothmanager()

        let managers = [
            Managers(
                icon: "1.circle",
                manager: DanaKitPumpManager(
                    rawValue: storage.getState(DanaKitPumpManager.self) ?? [:],
                    bluetoothManager: bluetooth
                )
            ),
            Managers(
                icon: "2.circle",
                manager: MedtrumKitPumpManager(
                    rawValue: storage.getState(MedtrumKitPumpManager.self) ?? [:],
                    bluetoothManager: bluetooth
                )
            ),
            Managers(
                icon: "3.circle",
                manager: TandemPumpManager(
                    rawValue: storage.getState(TandemPumpManager.self) ?? [:],
                    bluetoothManager: bluetooth
                )
            ),
            Managers(
                icon: "4.circle",
                manager: FlexKitPumpManager(
                    rawValue: storage.getState(FlexKitPumpManager.self) ?? [:],
                    bluetoothManager: bluetooth
                )
            ),
        ]
        // The first tab is the one shown at launch.
        let asked = managers.filter { $0.manager.title == SimulatorViewModel.pumpToStartAtLaunch }
        let others = managers.filter { $0.manager.title != SimulatorViewModel.pumpToStartAtLaunch }
        self.managers = asked + others
    }

    var body: some Scene {
        WindowGroup {
            MainView(pumpManagers: managers)
        }
    }
}

struct MainView: View {
    @State var pumpManagers: [Managers]

    var body: some View {
        TabView {
            ForEach($pumpManagers) { $item in
                SimulatorView(viewModel: SimulatorViewModel(pumpManager: $item.manager.wrappedValue))
                    .tabItem {
                        Label($item.manager.wrappedValue.title, systemImage: $item.icon.wrappedValue)
                    }
            }
        }
        .tabViewStyle(.sidebarAdaptable)
    }
}
