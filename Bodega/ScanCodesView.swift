import SwiftUI
import VisionKit

/// Lector de códigos con la cámara (VisionKit). Avisa cada código nuevo; el mismo código se acepta de nuevo tras 2,5 s.
struct BarcodeScanner: UIViewControllerRepresentable {
    var onCode: (String) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onCode: onCode) }

    func makeUIViewController(context: Context) -> DataScannerViewController {
        let vc = DataScannerViewController(
            recognizedDataTypes: [.barcode()],
            qualityLevel: .balanced,
            recognizesMultipleItems: false,
            isHighFrameRateTrackingEnabled: false,
            isPinchToZoomEnabled: true,
            isGuidanceEnabled: true,
            isHighlightingEnabled: true)
        vc.delegate = context.coordinator
        return vc
    }

    func updateUIViewController(_ vc: DataScannerViewController, context: Context) {
        context.coordinator.onCode = onCode
        if !vc.isScanning { try? vc.startScanning() }
    }

    static func dismantleUIViewController(_ vc: DataScannerViewController, coordinator: Coordinator) {
        vc.stopScanning()
    }

    final class Coordinator: NSObject, DataScannerViewControllerDelegate {
        var onCode: (String) -> Void
        private var last = ""
        private var lastTime = Date.distantPast

        init(onCode: @escaping (String) -> Void) { self.onCode = onCode }

        func dataScanner(_ dataScanner: DataScannerViewController, didAdd addedItems: [RecognizedItem], allItems: [RecognizedItem]) {
            for item in addedItems {
                guard case .barcode(let b) = item, let code = b.payloadStringValue else { continue }
                if code != last || Date().timeIntervalSince(lastTime) > 2.5 {
                    last = code
                    lastTime = Date()
                    onCode(code)
                }
            }
        }
    }
}

struct ScanCodesView: View {
    @EnvironmentObject var store: Store
    @State var manual = ""
    @State var cameraOn = true
    @FocusState var manualFocus: Bool

    var cameraAvailable: Bool { DataScannerViewController.isSupported && DataScannerViewController.isAvailable }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Picker("Modo", selection: $store.scan.mode) {
                        ForEach(ScanMode.allCases) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.segmented)

                    if cameraAvailable && cameraOn {
                        BarcodeScanner { code in store.handleScan(code) }
                            .frame(height: 260)
                            .clipShape(RoundedRectangle(cornerRadius: 14))
                    } else if !cameraAvailable {
                        Text("La cámara no está disponible para leer códigos. Revisa en Ajustes → Bodega 3D que tenga permiso de cámara.")
                            .font(.footnote).foregroundStyle(.secondary)
                    }

                    HStack {
                        TextField("Código a mano o lector Bluetooth", text: $manual)
                            .textFieldStyle(.roundedBorder)
                            .textInputAutocapitalization(.characters)
                            .autocorrectionDisabled()
                            .focused($manualFocus)
                            .submitLabel(.done)
                            .onSubmit(submitManual)
                        Button("OK", action: submitManual).buttonStyle(.bordered)
                    }

                    if store.scan.mode != .consulta {
                        Stepper("Cajas por lectura: \(store.scan.boxesPerScan)", value: $store.scan.boxesPerScan, in: 1...500)
                    }

                    messageBox
                    stateBox
                    movesList
                }
                .padding()
            }
            .navigationTitle("Escanear")
            .toolbar {
                if cameraAvailable {
                    Button { cameraOn.toggle() } label: {
                        Image(systemName: cameraOn ? "camera.fill" : "camera")
                    }
                }
            }
            .onChange(of: store.scan.mode) {
                store.scan.pendingProductId = nil
                store.scan.message = nil
                if store.scan.mode == .consulta { store.scan.locRackId = nil }
            }
            .sensoryFeedback(trigger: store.scan.message) { _, new in
                guard let new else { return nil }
                return new.kind == .err ? SensoryFeedback.error : SensoryFeedback.success
            }
        }
    }

    func submitManual() {
        store.handleScan(manual)
        manual = ""
        manualFocus = true
    }

    var hint: String {
        switch store.scan.mode {
        case .entrada: return "Escanea la ubicación (etiqueta del nivel) y luego cada caja. También funciona al revés."
        case .salida: return "Escanea el producto que sale. Si está en varias ubicaciones te pedirá la ubicación."
        case .consulta: return "Escanea una ubicación para ver qué tiene, o un producto para ver dónde está."
        }
    }

    @ViewBuilder var messageBox: some View {
        let m = store.scan.message
        let kind = m?.kind ?? .info
        let color: Color = kind == .ok ? .green : kind == .err ? .red : .blue
        Text(m?.text ?? hint)
            .font(.callout)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12)
            .background(color.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
            .foregroundStyle(color)
    }

    @ViewBuilder var stateBox: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("Ubicación activa:").foregroundStyle(.secondary)
                if let rid = store.scan.locRackId, let r = store.rack(rid) {
                    Text(r.loc(store.scan.locLevel)).bold()
                    Button("Soltar") { store.scan.locRackId = nil; store.scan.pendingProductId = nil }
                        .font(.caption).buttonStyle(.bordered)
                } else {
                    Text("—")
                }
            }
            HStack {
                Text("Producto pendiente:").foregroundStyle(.secondary)
                Text(store.scan.pendingProductId.flatMap { store.product($0)?.sku } ?? "—").bold()
            }
        }
        .font(.subheadline)
    }

    @ViewBuilder var movesList: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Últimos movimientos").font(.headline).padding(.top, 6)
            if store.data.moves.isEmpty {
                Text("Sin movimientos aún.").foregroundStyle(.secondary).font(.callout)
            }
            ForEach(Array(store.data.moves.prefix(15).enumerated()), id: \.offset) { _, m in
                HStack(spacing: 8) {
                    Text(store.moveDate(m).map { $0.formatted(date: .numeric, time: .shortened) } ?? "")
                        .foregroundStyle(.secondary)
                    Text("\(m.type == "in" ? "+" : "−")\(m.boxes)")
                        .bold().foregroundStyle(m.type == "in" ? .green : .red)
                    Text(store.product(m.productId)?.sku ?? "?")
                    Spacer()
                    Text(store.rack(m.rackId).map { $0.loc(m.level) } ?? "?").foregroundStyle(.secondary)
                }
                .font(.caption)
                Divider()
            }
        }
    }
}
