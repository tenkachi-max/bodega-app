import SwiftUI
import RoomPlan
import QuickLook
import simd

// MARK: - Resultado del escaneo convertido a medidas de bodega (cm, plano alineado a los muros)

struct DetectedRack: Identifiable {
    let id = UUID()
    var x: Double      // esquina en el plano de la pieza
    var y: Double
    var w: Double      // frente
    var d: Double      // profundidad
    var h: Double
    var rot90: Bool
    var include = true
}

struct RoomScanResult: Identifiable {
    let id = UUID()
    var w: Double
    var d: Double
    var racks: [DetectedRack]
    var modelURL: URL? = nil   // modelo 3D (USDZ) del escaneo, en una carpeta temporal hasta guardar
}

enum RoomConverter {
    static func r5(_ v: Double) -> Double { (v / 5).rounded() * 5 }

    /// Gira todo para que el muro más largo quede horizontal y mide la pieza como un rectángulo.
    static func convert(_ room: CapturedRoom) -> RoomScanResult {
        var pts: [SIMD2<Float>] = []
        var longest: Float = 0
        var mainDir = SIMD2<Float>(1, 0)
        for wall in room.walls {
            let t = wall.transform
            let c = SIMD2<Float>(t.columns.3.x, t.columns.3.z)
            var dir = SIMD2<Float>(t.columns.0.x, t.columns.0.z)
            let len = simd_length(dir)
            if len > 0 { dir /= len }
            let half = wall.dimensions.x / 2
            pts.append(c + dir * half)
            pts.append(c - dir * half)
            if wall.dimensions.x > longest { longest = wall.dimensions.x; mainDir = dir }
        }
        let ang = atan2(mainDir.y, mainDir.x)
        let cs = cos(ang), sn = sin(ang)
        func rot(_ p: SIMD2<Float>) -> SIMD2<Float> { SIMD2(p.x * cs + p.y * sn, -p.x * sn + p.y * cs) }

        let rp = pts.map(rot)
        guard let minX = rp.map(\.x).min(), let maxX = rp.map(\.x).max(),
              let minY = rp.map(\.y).min(), let maxY = rp.map(\.y).max() else {
            return RoomScanResult(w: 0, d: 0, racks: [])
        }

        var racks: [DetectedRack] = []
        for obj in room.objects {
            guard case .storage = obj.category else { continue }
            let t = obj.transform
            let c = rot(SIMD2<Float>(t.columns.3.x, t.columns.3.z))
            let a = atan2(t.columns.0.z, t.columns.0.x) - ang
            let rot90 = abs(sin(a)) > 0.707
            let w = Double(obj.dimensions.x) * 100, d = Double(obj.dimensions.z) * 100, h = Double(obj.dimensions.y) * 100
            let fw = rot90 ? d : w, fd = rot90 ? w : d
            racks.append(DetectedRack(
                x: r5(Double(c.x - minX) * 100 - fw / 2),
                y: r5(Double(c.y - minY) * 100 - fd / 2),
                w: r5(w), d: r5(d), h: r5(h), rot90: rot90))
        }
        return RoomScanResult(w: r5(Double(maxX - minX) * 100), d: r5(Double(maxY - minY) * 100), racks: racks)
    }
}

// MARK: - Captura con RoomPlan

final class RoomCaptureController: NSObject, ObservableObject, RoomCaptureViewDelegate {
    let view: RoomCaptureView
    @Published var result: CapturedRoom?
    @Published var processing = false
    @Published var errorText: String?
    private var cancelled = false

    override init() {
        view = RoomCaptureView(frame: .zero)
        super.init()
        view.delegate = self
    }

    required init?(coder: NSCoder) { fatalError("No se usa") }
    func encode(with coder: NSCoder) {}

    func start() {
        cancelled = false
        processing = false
        result = nil
        errorText = nil
        view.captureSession.run(configuration: RoomCaptureSession.Configuration())
    }

    func finish() {
        processing = true
        view.captureSession.stop()
    }

    func cancel() {
        cancelled = true
        view.captureSession.stop()
    }

    func captureView(shouldPresent roomDataForProcessing: CapturedRoomData, error: Error?) -> Bool {
        !cancelled
    }

    func captureView(didPresent processedResult: CapturedRoom, error: Error?) {
        DispatchQueue.main.async {
            self.processing = false
            if let error { self.errorText = error.localizedDescription }
            if !self.cancelled { self.result = processedResult }
        }
    }
}

struct RoomCaptureContainer: UIViewRepresentable {
    let capture: RoomCaptureController
    func makeUIView(context: Context) -> RoomCaptureView { capture.view }
    func updateUIView(_ uiView: RoomCaptureView, context: Context) {}
}

struct CaptureScreen: View {
    @ObservedObject var capture: RoomCaptureController
    var onClose: () -> Void

    var body: some View {
        ZStack {
            RoomCaptureContainer(capture: capture).ignoresSafeArea()
            VStack {
                HStack {
                    Button("Cancelar") { capture.cancel(); onClose() }
                        .buttonStyle(.bordered).tint(.white)
                    Spacer()
                }
                .padding()
                Spacer()
                if capture.processing {
                    ProgressView("Procesando la pieza…")
                        .padding().background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 12))
                        .padding(.bottom, 40)
                } else {
                    Button { capture.finish() } label: {
                        Label("Terminar escaneo", systemImage: "checkmark.circle.fill").font(.headline).padding(.horizontal)
                    }
                    .buttonStyle(.borderedProminent)
                    .padding(.bottom, 40)
                }
            }
        }
    }
}

// MARK: - Pantalla "Medir casona"

struct RoomScanView: View {
    @EnvironmentObject var store: Store
    @StateObject var capture = RoomCaptureController()
    @State var showCapture = false
    @State var pending: RoomScanResult?

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Text("Recorre cada pieza de la casona apuntando el iPhone a los muros, el piso y los racks. El LiDAR mide la pieza y detecta las estanterías con sus medidas. Escanea una pieza a la vez.")
                        .font(.callout)
                    if RoomCaptureSession.isSupported {
                        Button {
                            capture.start()
                            showCapture = true
                        } label: {
                            Label("Escanear una pieza", systemImage: "viewfinder")
                        }
                    } else {
                        Text("Este equipo no tiene LiDAR: no puede escanear piezas.").foregroundStyle(.secondary)
                    }
                    if let e = capture.errorText {
                        Text(e).font(.footnote).foregroundStyle(.red)
                    }
                }
                Section("Piezas guardadas") {
                    if store.data.zones.isEmpty {
                        Text("Aún no hay piezas.").foregroundStyle(.secondary)
                    }
                    ForEach(store.data.zones) { z in
                        NavigationLink {
                            ZoneDetailView(zoneId: z.id)
                        } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(z.name).font(.headline)
                                    Text("\(Int(z.w)) × \(Int(z.d)) cm · \(String(format: "%.1f", z.w * z.d / 10_000)) m² · \(store.racks(in: z.id).count) racks")
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                                if store.hasModel(zoneId: z.id) {
                                    Image(systemName: "cube").foregroundStyle(.blue)
                                }
                            }
                        }
                    }
                    .onDelete { idx in
                        let ids = idx.map { store.data.zones[$0].id }
                        ids.forEach(store.deleteZone)
                    }
                }
            }
            .navigationTitle("Medir casona")
            .fullScreenCover(isPresented: $showCapture) {
                CaptureScreen(capture: capture) { showCapture = false }
            }
            .sheet(item: $pending) { res in
                SaveRoomView(result: res)
            }
            .onReceive(capture.$result) { room in
                guard let room else { return }
                var res = RoomConverter.convert(room)
                let url = FileManager.default.temporaryDirectory.appendingPathComponent("escaneo-\(res.id.uuidString).usdz")
                do {
                    try room.export(to: url, exportOptions: .parametric)
                    res.modelURL = url
                } catch {
                    capture.errorText = "No se pudo crear el modelo 3D: \(error.localizedDescription)"
                }
                showCapture = false
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) { pending = res }
            }
        }
    }
}

struct SaveRoomView: View {
    @EnvironmentObject var store: Store
    @Environment(\.dismiss) var dismiss
    @State var result: RoomScanResult
    @State var name = ""
    @State var prefix = ""
    @State var show3D = false
    @State var fullScreen: URL?

    var planRects: [PlanRect] {
        result.racks.enumerated().map { i, r in
            PlanRect(id: r.id.uuidString, x: r.x, y: r.y, w: r.rot90 ? r.d : r.w, h: r.rot90 ? r.w : r.d,
                     label: "\(i + 1)", active: r.include)
        }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("Vista", selection: $show3D) {
                        Text("Plano").tag(false)
                        Text("Modelo 3D").tag(true)
                    }
                    .pickerStyle(.segmented)
                    if show3D, let url = result.modelURL {
                        Model3DView(url: url).frame(height: 300)
                        Button { fullScreen = url } label: {
                            Label("Ver en pantalla completa o en realidad aumentada", systemImage: "arkit")
                        }
                    } else if show3D {
                        Text("No hay modelo 3D de este escaneo.").foregroundStyle(.secondary)
                    } else {
                        PlanPreview(roomW: result.w, roomD: result.d, rects: planRects).frame(height: 300)
                    }
                } header: {
                    Text("Vista previa")
                } footer: {
                    Text(show3D ? "Arrastra para girar y pellizca para acercar."
                                : "Cuadrícula de 1 m. Los números corresponden a los racks de la lista; en gris los que no se guardarán.")
                }
                Section("Pieza") {
                    TextField("Nombre (ej. Living, Pieza 2)", text: $name)
                    LabeledContent("Ancho", value: "\(Int(result.w)) cm")
                    LabeledContent("Largo", value: "\(Int(result.d)) cm")
                    LabeledContent("Superficie", value: String(format: "%.1f m²", result.w * result.d / 10_000))
                }
                Section {
                    TextField("Prefijo para los códigos (ej. A → A-R01)", text: $prefix)
                        .textInputAutocapitalization(.characters)
                    if result.racks.isEmpty {
                        Text("No se detectaron estanterías. Puedes agregarlas después en la app web.")
                            .foregroundStyle(.secondary)
                    }
                    ForEach(result.racks.indices, id: \.self) { i in
                        let r = result.racks[i]
                        Toggle(isOn: $result.racks[i].include) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("\(i + 1). Estantería \(Int(r.w)) × \(Int(r.d)) × \(Int(r.h)) cm")
                                Text("Posición \(Int(r.x)), \(Int(r.y)) cm\(r.rot90 ? " · girada 90°" : "")")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                } header: {
                    Text("Racks detectados")
                } footer: {
                    Text("La altura de cada nivel se estima en partes iguales. Corrígela en Bodega → rack → Editar.")
                }
            }
            .navigationTitle("Guardar pieza")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Descartar") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Guardar") {
                        let zoneId = store.addScannedRoom(result, name: name, prefix: prefix)
                        if let url = result.modelURL { store.saveModel(from: url, zoneId: zoneId) }
                        dismiss()
                    }
                    .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
            .quickLookPreview($fullScreen)
        }
    }
}
