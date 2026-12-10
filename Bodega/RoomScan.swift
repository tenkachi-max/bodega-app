import SwiftUI
import RoomPlan
import ARKit
import QuickLook
import simd

// MARK: - Resultado del escaneo convertido a medidas de bodega (cm, plano alineado al muro más largo)

struct DetectedObject: Identifiable {
    enum Use: String, CaseIterable, Identifiable {
        case rack, furniture, ignore
        var id: String { rawValue }
        var title: String {
            switch self {
            case .rack: return "Rack"
            case .furniture: return "Mueble"
            case .ignore: return "Ignorar"
            }
        }
    }
    let id = UUID()
    var kind: String   // lo que detectó el LiDAR (Estantería, Mesa…)
    var x: Double      // esquina de la huella nominal en la pieza (igual que Rack)
    var y: Double
    var w: Double      // frente
    var d: Double      // profundidad
    var h: Double
    var rot: Double    // ángulo real en grados
    var use: Use
}

struct RoomScanResult: Identifiable {
    let id = UUID()
    var w: Double
    var d: Double
    var walls: [WallSeg] = []
    var openings: [Opening] = []
    var objects: [DetectedObject] = []
    var modelURL: URL? = nil   // modelo 3D (USDZ) del escaneo, en una carpeta temporal hasta guardar
}

enum RoomConverter {
    /// Centímetro exacto (antes se redondeaba a 5 cm).
    static func cm(_ v: Float) -> Double { (Double(v) * 100).rounded() }

    static let kindNames: [String: String] = [
        "storage": "Estantería / mueble de guardado", "table": "Mesa", "chair": "Silla", "sofa": "Sofá",
        "bed": "Cama", "refrigerator": "Refrigerador", "stove": "Cocina", "oven": "Horno",
        "dishwasher": "Lavavajillas", "sink": "Lavaplatos", "washerDryer": "Lavadora / secadora",
        "toilet": "WC", "bathtub": "Tina", "fireplace": "Chimenea", "television": "Televisor", "stairs": "Escalera",
    ]

    /// Alinea todo al muro más largo y guarda la forma real: muros, puertas, ventanas y todos los objetos,
    /// con su ángulo real y al centímetro.
    static func convert(_ room: CapturedRoom) -> RoomScanResult {
        func ends(_ t: simd_float4x4, _ width: Float) -> (SIMD2<Float>, SIMD2<Float>, SIMD2<Float>) {
            let c = SIMD2<Float>(t.columns.3.x, t.columns.3.z)
            var dir = SIMD2<Float>(t.columns.0.x, t.columns.0.z)
            let len = simd_length(dir)
            if len > 0 { dir /= len }
            return (c - dir * (width / 2), c + dir * (width / 2), dir)
        }

        var longest: Float = 0
        var mainDir = SIMD2<Float>(1, 0)
        var floorY = Float.greatestFiniteMagnitude
        for wall in room.walls {
            let e = ends(wall.transform, wall.dimensions.x)
            if wall.dimensions.x > longest { longest = wall.dimensions.x; mainDir = e.2 }
            floorY = min(floorY, wall.transform.columns.3.y - wall.dimensions.y / 2)
        }
        for obj in room.objects { floorY = min(floorY, obj.transform.columns.3.y - obj.dimensions.y / 2) }
        if floorY == Float.greatestFiniteMagnitude { floorY = 0 }

        let ang = atan2(mainDir.y, mainDir.x)
        let cs = cos(ang), sn = sin(ang)
        func rot(_ p: SIMD2<Float>) -> SIMD2<Float> { SIMD2(p.x * cs + p.y * sn, -p.x * sn + p.y * cs) }

        // Límites de la pieza: extremos de los muros (o centros de objetos si no hay muros)
        var pts: [SIMD2<Float>] = []
        for wall in room.walls {
            let e = ends(wall.transform, wall.dimensions.x)
            pts.append(rot(e.0)); pts.append(rot(e.1))
        }
        if pts.isEmpty {
            for obj in room.objects { pts.append(rot(SIMD2(obj.transform.columns.3.x, obj.transform.columns.3.z))) }
        }
        guard let minX = pts.map(\.x).min(), let maxX = pts.map(\.x).max(),
              let minY = pts.map(\.y).min(), let maxY = pts.map(\.y).max() else {
            return RoomScanResult(w: 0, d: 0)
        }
        func plan(_ p: SIMD2<Float>) -> (Double, Double) { let q = rot(p); return (cm(q.x - minX), cm(q.y - minY)) }

        var res = RoomScanResult(w: cm(maxX - minX), d: cm(maxY - minY))

        for wall in room.walls {
            let e = ends(wall.transform, wall.dimensions.x)
            let a = plan(e.0), b = plan(e.1)
            res.walls.append(WallSeg(x1: a.0, y1: a.1, x2: b.0, y2: b.1, h: cm(wall.dimensions.y)))
        }

        let groups: [(String, [CapturedRoom.Surface])] = [("door", room.doors), ("window", room.windows), ("opening", room.openings)]
        for (type, list) in groups {
            for o in list {
                let e = ends(o.transform, o.dimensions.x)
                let a = plan(e.0), b = plan(e.1)
                let bottom = o.transform.columns.3.y - o.dimensions.y / 2 - floorY
                res.openings.append(Opening(type: type, x1: a.0, y1: a.1, x2: b.0, y2: b.1,
                                            h: cm(o.dimensions.y), z0: max(0, cm(bottom))))
            }
        }

        for obj in room.objects {
            let t = obj.transform
            let c = rot(SIMD2<Float>(t.columns.3.x, t.columns.3.z))
            let aRad = Double(atan2(t.columns.0.z, t.columns.0.x) - ang)
            let deg = (normAngle(aRad * 180 / .pi) * 2).rounded() / 2   // medio grado
            let w = cm(obj.dimensions.x), d = cm(obj.dimensions.z), h = cm(obj.dimensions.y)
            let isRot = abs(sin(aRad)) > 0.707
            let fw = isRot ? d : w, fd = isRot ? w : d
            let key = String(describing: obj.category)
            let isStorage = key == "storage"
            res.objects.append(DetectedObject(
                kind: kindNames[key] ?? "Mueble",
                x: cm(c.x - minX) - fw / 2, y: cm(c.y - minY) - fd / 2,
                w: w, d: d, h: h, rot: deg,
                use: isStorage ? .rack : .furniture))
        }
        return res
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
    @State var tape: ARTask?
    @State var tapeResult: String?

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
                    if ARWorldTrackingConfiguration.isSupported {
                        Button { tape = ARTask(mode: .distance) } label: {
                            Label("Huincha virtual (medir una distancia)", systemImage: "ruler")
                        }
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
                                    Text("\(Int(z.w)) × \(Int(z.d)) cm · \(String(format: "%.1f", z.w * z.d / 10_000)) m² · \(store.racks(in: z.id).count) racks · \(store.furniture(in: z.id).count) muebles")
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
            .fullScreenCover(item: $tape) { t in
                ARMeasureView(mode: t.mode, title: "Huincha virtual") { pts in
                    if pts.count >= 2 {
                        tapeResult = String(format: "Distancia: %.1f cm\nHorizontal: %.1f cm", ARMath.dist(pts[0], pts[1]), ARMath.hdist(pts[0], pts[1]))
                    }
                }
            }
            .alert("Medición", isPresented: Binding(get: { tapeResult != nil }, set: { if !$0 { tapeResult = nil } })) {
                Button("OK", role: .cancel) {}
            } message: { Text(tapeResult ?? "") }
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

extension DetectedObject: Footprint {}

struct SaveRoomView: View {
    @EnvironmentObject var store: Store
    @Environment(\.dismiss) var dismiss
    @State var result: RoomScanResult
    @State var name = ""
    @State var prefix = ""
    @State var show3D = false
    @State var fullScreen: URL?

    var planRects: [PlanRect] {
        result.objects.enumerated().map { i, o in
            PlanRect(id: o.id.uuidString, x: o.x, y: o.y, w: o.footW, h: o.footD, rot: o.residual,
                     label: "\(i + 1)", style: o.use == .rack ? .rack : o.use == .furniture ? .furniture : .inactive)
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
                        PlanPreview(roomW: result.w, roomD: result.d, walls: result.walls,
                                    openings: result.openings, rects: planRects)
                            .frame(height: 300)
                    }
                } header: {
                    Text("Vista previa")
                } footer: {
                    Text(show3D ? "Arrastra para girar y pellizca para acercar."
                                : "Cuadrícula de 1 m. Azul: racks · gris: muebles · punteado: ignorados · naranjo: puertas · celeste: ventanas.")
                }
                Section("Pieza") {
                    TextField("Nombre (ej. Living, Pieza 2)", text: $name)
                    LabeledContent("Ancho total", value: "\(Int(result.w)) cm")
                    LabeledContent("Largo total", value: "\(Int(result.d)) cm")
                    LabeledContent("Muros", value: "\(result.walls.count)")
                    LabeledContent("Puertas / ventanas / vanos", value: "\(count("door")) / \(count("window")) / \(count("opening"))")
                }
                Section {
                    TextField("Prefijo para los códigos (ej. A → A-R01)", text: $prefix)
                        .textInputAutocapitalization(.characters)
                    if result.objects.isEmpty {
                        Text("No se detectaron muebles ni estanterías.").foregroundStyle(.secondary)
                    }
                    ForEach(result.objects.indices, id: \.self) { i in
                        let o = result.objects[i]
                        VStack(alignment: .leading, spacing: 6) {
                            Text("\(i + 1). \(o.kind)").bold()
                            Text("\(Int(o.w)) × \(Int(o.d)) × \(Int(o.h)) cm · pos. \(Int(o.x)), \(Int(o.y)) cm · \(angleText(o.rot))")
                                .font(.caption).foregroundStyle(.secondary)
                            Picker("Guardar como", selection: $result.objects[i].use) {
                                ForEach(DetectedObject.Use.allCases) { Text($0.title).tag($0) }
                            }
                            .pickerStyle(.segmented)
                        }
                        .padding(.vertical, 2)
                    }
                } header: {
                    Text("Objetos detectados")
                } footer: {
                    Text("Marca como Rack lo que guarda productos y como Mueble lo que solo ocupa espacio (mesas, escritorios, refrigeradores). La altura de cada nivel de los racks se estima en partes iguales: corrígela en Bodega → rack → Editar.")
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

    func count(_ type: String) -> Int { result.openings.filter { $0.type == type }.count }
}

func angleText(_ deg: Double) -> String {
    deg == 0 ? "sin giro" : "giro \(String(format: "%.1f", deg))°"
}
