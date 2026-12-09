import SwiftUI

@main
struct BodegaApp: App {
    @StateObject var store = Store()

    var body: some Scene {
        WindowGroup {
            TabView {
                ScanCodesView()
                    .tabItem { Label("Escanear", systemImage: "barcode.viewfinder") }
                WarehouseView()
                    .tabItem { Label("Bodega", systemImage: "shippingbox") }
                RoomScanView()
                    .tabItem { Label("Medir casona", systemImage: "cube.transparent") }
                DataView()
                    .tabItem { Label("Datos", systemImage: "arrow.up.arrow.down.square") }
            }
            .environmentObject(store)
        }
    }
}
