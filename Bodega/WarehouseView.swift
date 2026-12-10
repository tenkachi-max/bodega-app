import SwiftUI

func categoryColor(_ cat: String) -> Color {
    let c = categoryColors[cat] ?? (0.42, 0.45, 0.5)
    return Color(red: c.0, green: c.1, blue: c.2)
}

func occColor(_ f: Double) -> Color { f == 0 ? .gray.opacity(0.4) : f < 0.6 ? .green : f < 0.9 ? .orange : .red }

struct WarehouseView: View {
    @EnvironmentObject var store: Store
    @State var show3D = false

    var body: some View {
        NavigationStack {
            List {
                if store.data.zones.isEmpty {
                    ContentUnavailableView("Sin piezas", systemImage: "house",
                        description: Text("Escanea una pieza en «Medir casona» o importa los datos de la app web en «Datos»."))
                }
                ForEach(store.data.zones) { z in
                    Section {
                        let rs = store.racks(in: z.id)
                        if rs.isEmpty { Text("Sin racks").foregroundStyle(.secondary) }
                        ForEach(rs) { r in
                            NavigationLink(value: r.id) { RackRow(rack: r) }
                        }
                        .onDelete { idx in
                            let ids = idx.map { rs[$0].id }
                            ids.forEach(store.deleteRack)
                        }
                    } header: {
                        Text("\(z.name) · \(Int(z.w)) × \(Int(z.d)) cm")
                    }
                }
            }
            .navigationTitle("Bodega")
            .navigationDestination(for: String.self) { id in RackDetailView(rackId: id) }
            .toolbar {
                if !store.data.zones.isEmpty {
                    Button { show3D = true } label: { Label("Ver en 3D", systemImage: "cube") }
                }
            }
            .fullScreenCover(isPresented: $show3D) { WarehouseSceneScreen() }
        }
    }
}

struct RackRow: View {
    @EnvironmentObject var store: Store
    let rack: Rack

    var body: some View {
        let occ = store.rackOcc(rack)
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(rack.code).font(.headline)
                Spacer()
                Text("\(Int((occ * 100).rounded()))%").foregroundStyle(occColor(occ)).bold()
            }
            Text("\(Int(rack.w)) × \(Int(rack.d)) × \(Int(rack.totalHeight)) cm · \(rack.levelHeights.count) niveles")
                .font(.caption).foregroundStyle(.secondary)
            ProgressView(value: occ).tint(occColor(occ))
        }
        .padding(.vertical, 2)
    }
}

struct RackDetailView: View {
    @EnvironmentObject var store: Store
    let rackId: String
    @State var editing = false
    @State var arTask: ARTask?
    @State var arResult: String?

    var body: some View {
        if let r = store.rack(rackId) {
            List {
                Section {
                    LabeledContent("Pieza", value: store.zone(r.zoneId)?.name ?? "—")
                    LabeledContent("Medidas", value: "\(Int(r.w)) × \(Int(r.d)) × \(Int(r.totalHeight)) cm")
                    LabeledContent("Posición en la pieza", value: "\(Int(r.x)), \(Int(r.y)) cm · \(angleText(r.rot))")
                    LabeledContent("Carga por nivel", value: r.kg > 0 ? "\(Int(r.kg)) kg" : "sin límite")
                }
                ForEach(Array(r.levelHeights.enumerated()).reversed(), id: \.offset) { li, h in
                    Section {
                        let occ = store.levelOcc(r, li)
                        ProgressView(value: occ).tint(occColor(occ))
                        let items = store.placementsAt(r, li)
                        if items.isEmpty { Text("Vacío").foregroundStyle(.secondary) }
                        ForEach(items) { x in
                            if let p = store.product(x.productId) {
                                HStack {
                                    Circle().fill(categoryColor(p.cat)).frame(width: 10, height: 10)
                                    VStack(alignment: .leading) {
                                        Text(p.sku).bold()
                                        Text(p.name).font(.caption).foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    Text("\(x.boxes) cajas")
                                }
                            }
                        }
                    } header: {
                        Text("\(r.loc(li)) · alto libre \(Int(h)) cm · \(Int(store.usedKg(r, li))) kg")
                    }
                }
            }
            .navigationTitle(r.code)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Button { arTask = ARTask(mode: .levels(shelfT: r.shelfT)) } label: {
                            Label("Medir niveles con AR", systemImage: "ruler")
                        }
                        Button { arTask = ARTask(mode: .rackSize) } label: {
                            Label("Medir frente y fondo con AR", systemImage: "square.dashed")
                        }
                    } label: { Label("Medir", systemImage: "arkit") }
                }
                ToolbarItem(placement: .topBarTrailing) { Button("Editar") { editing = true } }
            }
            .sheet(isPresented: $editing) { RackEditView(rack: r) }
            .fullScreenCover(item: $arTask) { task in
                ARMeasureView(mode: task.mode, title: "Rack \(r.code)") { pts in
                    switch task.mode {
                    case .levels(let shelfT):
                        let ls = ARMath.levels(pts, shelfT: shelfT)
                        store.applyLevels(rackId: r.id, heights: ls)
                        arResult = "Niveles guardados (abajo → arriba): " + ls.map { "\(Int($0))" }.joined(separator: ", ") + " cm."
                    case .rackSize:
                        if let sz = ARMath.rackSize(pts) {
                            store.applyRackSize(rackId: r.id, w: sz.w, d: sz.d)
                            arResult = "Frente \(Int(sz.w)) cm y fondo \(Int(sz.d)) cm guardados (antes \(Int(r.w)) × \(Int(r.d)) cm). El centro del rack se mantuvo en su lugar."
                        }
                    case .distance:
                        break
                    }
                }
            }
            .alert("Medición guardada", isPresented: Binding(get: { arResult != nil }, set: { if !$0 { arResult = nil } })) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(arResult ?? "")
            }
        } else {
            ContentUnavailableView("Rack eliminado", systemImage: "trash")
        }
    }
}

struct RackEditView: View {
    @EnvironmentObject var store: Store
    @Environment(\.dismiss) var dismiss
    @State var rack: Rack

    var body: some View {
        NavigationStack {
            Form {
                Section("Rack") {
                    TextField("Código", text: $rack.code).textInputAutocapitalization(.characters)
                    number("Ancho / frente (cm)", $rack.w)
                    number("Profundidad (cm)", $rack.d)
                    number("Posición X en la pieza (cm)", $rack.x)
                    number("Posición Y en la pieza (cm)", $rack.y)
                    number("Ángulo (°) · 0 = frente horizontal, 90 = girado", $rack.rot)
                }
                Section {
                    TextField("Ej: 45,40,40,40", text: $rack.levels)
                        .keyboardType(.numbersAndPunctuation)
                    number("Grosor bandeja (cm)", $rack.shelfT)
                    number("Carga máx. por nivel (kg, 0 = sin límite)", $rack.kg)
                } header: {
                    Text("Niveles")
                } footer: {
                    Text("Altura libre de cada nivel de abajo hacia arriba, medida de bandeja a bandeja, separadas por coma.")
                }
            }
            .navigationTitle("Editar \(rack.code)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancelar") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Guardar") { store.updateRack(rack); dismiss() }
                        .disabled(rack.code.isEmpty || rack.levelHeights.isEmpty || rack.w <= 0 || rack.d <= 0)
                }
            }
        }
    }

    func number(_ title: String, _ value: Binding<Double>) -> some View {
        LabeledContent(title) {
            TextField(title, value: value, format: .number)
                .keyboardType(.decimalPad)
                .multilineTextAlignment(.trailing)
                .frame(maxWidth: 110)
        }
    }
}
