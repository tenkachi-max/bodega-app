import SwiftUI
import ARKit
import SceneKit

// Medición con realidad aumentada + LiDAR: se apunta una mira central a la superficie y se marca.
// Sirve para lo que el escaneo de la pieza no ve: altura de cada nivel, frente y fondo exactos de
// un rack, y distancias de control (huincha virtual).

enum ARMode: Equatable {
    case levels(shelfT: Double)   // marcar la superficie de cada bandeja, de abajo hacia arriba
    case rackSize                 // 3 esquinas: delantera izq., delantera der., trasera der.
    case distance                 // 2 puntos

    var maxPoints: Int? {
        switch self {
        case .levels: return nil
        case .rackSize: return 3
        case .distance: return 2
        }
    }
    var minPoints: Int {
        switch self {
        case .levels: return 2
        case .rackSize: return 3
        case .distance: return 2
        }
    }
}

struct ARTask: Identifiable {
    let id = UUID()
    let mode: ARMode
}

enum ARMath {
    /// Distancia horizontal en cm (ignora la altura).
    static func hdist(_ a: SIMD3<Float>, _ b: SIMD3<Float>) -> Double {
        let dx = Double(a.x - b.x), dz = Double(a.z - b.z)
        return ((dx * dx + dz * dz).squareRoot() * 100 * 10).rounded() / 10
    }
    static func dist(_ a: SIMD3<Float>, _ b: SIMD3<Float>) -> Double {
        (Double(simd_distance(a, b)) * 100 * 10).rounded() / 10
    }
    /// Altura libre de cada nivel: distancia entre superficies de bandejas consecutivas menos el grosor de la bandeja.
    static func levels(_ pts: [SIMD3<Float>], shelfT: Double) -> [Double] {
        let ys = pts.map { Double($0.y) * 100 }.sorted()
        guard ys.count >= 2 else { return [] }
        return (0..<(ys.count - 1)).map { i in max(1, (ys[i + 1] - ys[i] - shelfT).rounded()) }
    }
    /// Frente y fondo a partir de 3 esquinas.
    static func rackSize(_ pts: [SIMD3<Float>]) -> (w: Double, d: Double)? {
        guard pts.count >= 3 else { return nil }
        return (hdist(pts[0], pts[1]).rounded(), hdist(pts[1], pts[2]).rounded())
    }
}

final class ARMeasureController: NSObject, ObservableObject, ARSCNViewDelegate {
    let view = ARSCNView(frame: .zero)
    @Published var points: [SIMD3<Float>] = []
    @Published var trackingText = "Mueve el iPhone lentamente para reconocer el lugar…"
    @Published var ready = false
    @Published var lastError: String?
    private var markers: [SCNNode] = []

    override init() {
        super.init()
        view.delegate = self
        view.automaticallyUpdatesLighting = true
    }

    func start() {
        let cfg = ARWorldTrackingConfiguration()
        cfg.planeDetection = [.horizontal, .vertical]
        if ARWorldTrackingConfiguration.supportsSceneReconstruction(.mesh) { cfg.sceneReconstruction = .mesh }
        if ARWorldTrackingConfiguration.supportsFrameSemantics(.sceneDepth) { cfg.frameSemantics.insert(.sceneDepth) }
        view.session.run(cfg, options: [.resetTracking, .removeExistingAnchors])
    }

    func pause() { view.session.pause() }

    /// Marca el punto que está bajo la mira central.
    func mark() {
        let center = CGPoint(x: view.bounds.midX, y: view.bounds.midY)
        guard let q = view.raycastQuery(from: center, allowing: .estimatedPlane, alignment: .any),
              let hit = view.session.raycast(q).first else {
            lastError = "No se detectó una superficie en la mira. Acércate o apunta a una zona con textura."
            return
        }
        lastError = nil
        let c = hit.worldTransform.columns.3
        let p = SIMD3<Float>(c.x, c.y, c.z)
        points.append(p)
        let s = SCNSphere(radius: 0.007)
        s.firstMaterial?.diffuse.contents = UIColor.systemRed
        s.firstMaterial?.lightingModel = .constant
        let n = SCNNode(geometry: s)
        n.simdPosition = p
        view.scene.rootNode.addChildNode(n)
        markers.append(n)
    }

    func undo() {
        guard !points.isEmpty else { return }
        points.removeLast()
        markers.removeLast().removeFromParentNode()
    }

    func session(_ session: ARSession, cameraDidChangeTrackingState camera: ARCamera) {
        let text: String
        let ok: Bool
        switch camera.trackingState {
        case .normal:
            text = "Listo para medir"; ok = true
        case .notAvailable:
            text = "Realidad aumentada no disponible"; ok = false
        case .limited(let reason):
            ok = false
            switch reason {
            case .excessiveMotion: text = "Muévete más lento"
            case .insufficientFeatures: text = "Falta luz o textura: apunta a otra zona"
            case .initializing, .relocalizing: text = "Reconociendo el lugar…"
            @unknown default: text = "Reconociendo el lugar…"
            }
        }
        DispatchQueue.main.async {
            self.trackingText = text
            self.ready = ok
        }
    }
}

struct ARContainer: UIViewRepresentable {
    let ar: ARMeasureController
    func makeUIView(context: Context) -> ARSCNView { ar.view }
    func updateUIView(_ uiView: ARSCNView, context: Context) {}
}

struct ARMeasureView: View {
    let mode: ARMode
    var title: String
    var onDone: ([SIMD3<Float>]) -> Void
    @StateObject var ar = ARMeasureController()
    @Environment(\.dismiss) var dismiss

    var instruction: String {
        let n = ar.points.count
        switch mode {
        case .levels:
            return n == 0
                ? "Apunta la cruz a la superficie de la bandeja más baja (donde se apoyan las cajas) y toca Marcar."
                : "Ahora la bandeja siguiente hacia arriba. Termina con la bandeja superior (el techo del último nivel)."
        case .rackSize:
            let steps = ["Marca la esquina DELANTERA IZQUIERDA del rack (sobre una bandeja).",
                         "Marca la esquina DELANTERA DERECHA, a la misma altura.",
                         "Marca la esquina TRASERA DERECHA, a la misma altura.",
                         "Listo. Revisa las medidas y toca Guardar."]
            return steps[min(n, 3)]
        case .distance:
            return ["Marca el punto inicial.", "Marca el punto final.", "Listo."][min(n, 2)]
        }
    }

    var result: String? {
        let p = ar.points
        switch mode {
        case .levels(let shelfT):
            let ls = ARMath.levels(p, shelfT: shelfT)
            guard !ls.isEmpty else { return nil }
            return "Niveles (abajo → arriba): " + ls.map { "\(Int($0))" }.joined(separator: ", ") + " cm"
        case .rackSize:
            if p.count >= 3, let s = ARMath.rackSize(p) { return "Frente \(Int(s.w)) cm · Fondo \(Int(s.d)) cm" }
            if p.count == 2 { return "Frente \(Int(ARMath.hdist(p[0], p[1]).rounded())) cm" }
            return nil
        case .distance:
            guard p.count >= 2 else { return nil }
            return String(format: "Distancia %.1f cm · horizontal %.1f cm", ARMath.dist(p[0], p[1]), ARMath.hdist(p[0], p[1]))
        }
    }

    var body: some View {
        ZStack {
            ARContainer(ar: ar).ignoresSafeArea()
            Image(systemName: "plus")
                .font(.system(size: 34, weight: .thin))
                .foregroundStyle(.white)
                .shadow(color: .black, radius: 2)
            VStack(spacing: 10) {
                HStack {
                    Button("Cancelar") { dismiss() }.buttonStyle(.bordered).tint(.white)
                    Spacer()
                    Text(ar.trackingText)
                        .font(.caption)
                        .padding(6)
                        .background(ar.ready ? Color.green.opacity(0.7) : Color.orange.opacity(0.8), in: Capsule())
                        .foregroundStyle(.white)
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text(title).font(.headline)
                    Text(instruction).font(.callout)
                    if let e = ar.lastError { Text(e).font(.caption).foregroundStyle(.red) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(10)
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 12))
                Spacer()
                if let r = result {
                    Text(r).font(.headline)
                        .padding(10)
                        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 12))
                }
                HStack(spacing: 14) {
                    Button { ar.undo() } label: { Label("Deshacer", systemImage: "arrow.uturn.backward") }
                        .buttonStyle(.bordered).tint(.white)
                        .disabled(ar.points.isEmpty)
                    Button { ar.mark() } label: {
                        Label("Marcar", systemImage: "scope").font(.title3.bold()).padding(.horizontal, 8)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(mode.maxPoints.map { ar.points.count >= $0 } ?? false)
                    Button("Guardar") {
                        onDone(ar.points)
                        dismiss()
                    }
                    .buttonStyle(.borderedProminent).tint(.green)
                    .disabled(ar.points.count < mode.minPoints)
                }
                .padding(.bottom, 24)
            }
            .padding()
        }
        .onAppear { ar.start() }
        .onDisappear { ar.pause() }
        .sensoryFeedback(.impact, trigger: ar.points.count)
    }
}
