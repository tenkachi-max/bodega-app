import SwiftUI
import UniformTypeIdentifiers

struct DataView: View {
    @EnvironmentObject var store: Store
    @State var importing = false
    @State var toImport: WarehouseData?
    @State var confirmClear = false
    @State var errorText: String?

    var body: some View {
        NavigationStack {
            List {
                Section("En este iPhone") {
                    LabeledContent("Piezas", value: "\(store.data.zones.count)")
                    LabeledContent("Racks", value: "\(store.data.racks.count)")
                    LabeledContent("Productos", value: "\(store.data.products.count)")
                    LabeledContent("Ubicaciones con stock", value: "\(store.data.placements.count)")
                    LabeledContent("Movimientos", value: "\(store.data.moves.count)")
                }
                Section {
                    ShareLink(item: store.exportFile()) {
                        Label("Exportar a la app web", systemImage: "square.and.arrow.up")
                    }
                    Button { importing = true } label: {
                        Label("Importar desde la app web", systemImage: "square.and.arrow.down")
                    }
                } header: {
                    Text("Intercambio con el PC")
                } footer: {
                    Text("Exporta el archivo y ábrelo en la app web con Datos → Importar JSON (por AirDrop, correo o WhatsApp). Para traer productos y racks desde el PC, exporta el JSON en la web y elige «Importar». Más adelante se sincronizará solo con una base de datos compartida.")
                }
                Section {
                    Button("Borrar todos los datos del iPhone", role: .destructive) { confirmClear = true }
                }
                if let errorText {
                    Section { Text(errorText).foregroundStyle(.red) }
                }
            }
            .navigationTitle("Datos")
            .fileImporter(isPresented: $importing, allowedContentTypes: [.json]) { result in
                do {
                    let url = try result.get()
                    let ok = url.startAccessingSecurityScopedResource()
                    defer { if ok { url.stopAccessingSecurityScopedResource() } }
                    let raw = try Data(contentsOf: url)
                    let d = try JSONDecoder().decode(WarehouseData.self, from: raw)
                    if d.zones.isEmpty && d.racks.isEmpty && d.products.isEmpty {
                        errorText = "El archivo no tiene datos de bodega."
                    } else {
                        errorText = nil
                        toImport = d
                    }
                } catch {
                    errorText = "No se pudo leer el archivo: \(error.localizedDescription)"
                }
            }
            .confirmationDialog("¿Reemplazar los datos del iPhone con los del archivo?",
                                isPresented: Binding(get: { toImport != nil }, set: { if !$0 { toImport = nil } }),
                                titleVisibility: .visible) {
                Button("Reemplazar", role: .destructive) {
                    if let d = toImport { store.data = d }
                    toImport = nil
                }
            } message: {
                if let d = toImport {
                    Text("\(d.zones.count) piezas, \(d.racks.count) racks, \(d.products.count) productos. Lo que hay ahora en el iPhone se pierde (exporta antes si lo necesitas).")
                }
            }
            .confirmationDialog("¿Borrar todo?", isPresented: $confirmClear, titleVisibility: .visible) {
                Button("Borrar", role: .destructive) { store.data = WarehouseData() }
            }
        }
    }
}
