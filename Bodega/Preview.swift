import SwiftUI
import SceneKit
import QuickLook

// MARK: - Plano 2D de una pieza: muros reales, puertas, ventanas, racks y muebles

struct PlanRect: Identifiable {
    enum Style { case rack, furniture, inactive }
    let id: String
    var x: Double      // esquina de la huella nominal
    var y: Double
    var w: Double      // huella nominal (ya girada 0°/90°)
    var h: Double
    var rot: Double    // giro adicional en grados
    var label: String
    var style: Style
}

struct PlanPreview: View {
    var roomW: Double
    var roomD: Double
    var walls: [WallSeg] = []
    var openings: [Opening] = []
    var rects: [PlanRect]
    var highlightWall: Int? = nil

    var body: some View {
        Canvas { ctx, size in
            guard roomW > 0, roomD > 0 else { return }
            let pad: CGFloat = 26
            let W = CGFloat(roomW), D = CGFloat(roomD)
            let s: CGFloat = min((size.width - 2 * pad) / W, (size.height - 2 * pad) / D)
            let room = CGRect(x: (size.width - W * s) / 2, y: (size.height - D * s) / 2,
                              width: W * s, height: D * s)
            func pt(_ x: Double, _ y: Double) -> CGPoint {
                CGPoint(x: room.minX + CGFloat(x) * s, y: room.minY + CGFloat(y) * s)
            }

            ctx.fill(Path(room), with: .color(.gray.opacity(0.06)))
            var grid = Path()
            var gx: CGFloat = 100
            while gx < W {
                grid.move(to: CGPoint(x: room.minX + gx * s, y: room.minY))
                grid.addLine(to: CGPoint(x: room.minX + gx * s, y: room.maxY))
                gx += 100
            }
            var gy: CGFloat = 100
            while gy < D {
                grid.move(to: CGPoint(x: room.minX, y: room.minY + gy * s))
                grid.addLine(to: CGPoint(x: room.maxX, y: room.minY + gy * s))
                gy += 100
            }
            ctx.stroke(grid, with: .color(.gray.opacity(0.22)), lineWidth: 0.5)

            if walls.isEmpty {
                ctx.stroke(Path(room), with: .color(.primary.opacity(0.75)), lineWidth: 2)
            } else {
                var wp = Path()
                for w in walls { wp.move(to: pt(w.x1, w.y1)); wp.addLine(to: pt(w.x2, w.y2)) }
                ctx.stroke(wp, with: .color(.primary.opacity(0.85)), style: StrokeStyle(lineWidth: 3, lineCap: .round))
                if let hi = highlightWall, walls.indices.contains(hi) {
                    var hp = Path()
                    hp.move(to: pt(walls[hi].x1, walls[hi].y1)); hp.addLine(to: pt(walls[hi].x2, walls[hi].y2))
                    ctx.stroke(hp, with: .color(.red), style: StrokeStyle(lineWidth: 6, lineCap: .round))
                }
            }
            for o in openings {
                var op = Path()
                op.move(to: pt(o.x1, o.y1)); op.addLine(to: pt(o.x2, o.y2))
                let color: Color = o.type == "door" ? .orange : o.type == "window" ? .cyan : .purple
                ctx.stroke(op, with: .color(color), style: StrokeStyle(lineWidth: 5, lineCap: .butt, dash: o.type == "opening" ? [4, 3] : []))
            }

            for r in rects {
                let w = CGFloat(r.w) * s, h = CGFloat(r.h) * s
                let c = pt(r.x + r.w / 2, r.y + r.h / 2)
                let t = CGAffineTransform(rotationAngle: CGFloat(r.rot * .pi / 180))
                    .concatenating(CGAffineTransform(translationX: c.x, y: c.y))
                let path = Path(CGRect(x: -w / 2, y: -h / 2, width: w, height: h)).applying(t)
                switch r.style {
                case .rack:
                    ctx.fill(path, with: .color(.blue.opacity(0.3)))
                    ctx.stroke(path, with: .color(.blue), lineWidth: 1.5)
                case .furniture:
                    ctx.fill(path, with: .color(.gray.opacity(0.35)))
                    ctx.stroke(path, with: .color(.gray), lineWidth: 1.2)
                case .inactive:
                    ctx.stroke(path, with: .color(.gray.opacity(0.6)), style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
                }
                ctx.draw(Text(r.label).font(.system(size: 9, weight: .bold))
                            .foregroundStyle(r.style == .inactive ? Color.secondary : Color.primary), at: c)
            }

            ctx.draw(Text("\(Int(roomW)) cm").font(.caption2).foregroundStyle(.secondary),
                     at: CGPoint(x: room.midX, y: room.minY - 10))
            ctx.drawLayer { layer in
                layer.translateBy(x: room.maxX + 11, y: room.midY)
                layer.rotate(by: .degrees(90))
                layer.draw(Text("\(Int(roomD)) cm").font(.caption2).foregroundStyle(.secondary), at: .zero)
            }
        }
    }
}

// MARK: - Modelo 3D del escaneo (USDZ de RoomPlan)

struct Model3DView: View {
    let url: URL
    @State var scene: SCNScene?
    @State var failed = false

    var body: some View {
        Group {
            if let scene {
                SceneView(scene: scene, options: [.allowsCameraControl, .autoenablesDefaultLighting])
            } else if failed {
                Text("No se pudo abrir el modelo 3D.").foregroundStyle(.secondary)
            } else {
                ProgressView()
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .task(id: url) {
            if let sc = try? SCNScene(url: url, options: nil) {
                sc.background.contents = UIColor.secondarySystemBackground
                scene = sc
            } else {
                failed = true
            }
        }
    }
}

// MARK: - Detalle de una pieza guardada

struct ZoneDetailView: View {
    @EnvironmentObject var store: Store
    let zoneId: String
    @State var mode = 0          // 0 plano · 1 3D con medidas · 2 escaneo original
    @State var fullScreen: URL?
    @State var calibrating = false

    var body: some View {
        if let z = store.zone(zoneId) {
            let racks = store.racks(in: z.id)
            let furniture = store.furniture(in: z.id)
            let hasModel = store.hasModel(zoneId: z.id)
            List {
                Section {
                    Picker("Vista", selection: $mode) {
                        Text("Plano").tag(0)
                        Text("3D").tag(1)
                        if hasModel { Text("Escaneo").tag(2) }
                    }
                    .pickerStyle(.segmented)
                    if mode == 1 {
                        WarehouseSceneView(zoneIds: [z.id]).frame(height: 340)
                            .clipShape(RoundedRectangle(cornerRadius: 10))
                    } else if mode == 2 && hasModel {
                        Model3DView(url: Store.modelURL(zoneId: z.id)).frame(height: 320)
                        Button { fullScreen = Store.modelURL(zoneId: z.id) } label: {
                            Label("Ver en pantalla completa o en realidad aumentada", systemImage: "arkit")
                        }
                    } else {
                        PlanPreview(roomW: z.w, roomD: z.d, walls: z.walls, openings: z.openings,
                                    rects: racks.map { r in
                                        PlanRect(id: r.id, x: r.x, y: r.y, w: r.footW, h: r.footD, rot: r.residual,
                                                 label: r.code, style: .rack)
                                    } + furniture.map { f in
                                        PlanRect(id: f.id, x: f.x, y: f.y, w: f.footW, h: f.footD, rot: f.residual,
                                                 label: "", style: .furniture)
                                    })
                        .frame(height: 320)
                    }
                } footer: {
                    Text(mode == 1 ? "Armado con las medidas guardadas: racks, niveles y cajas con stock. Arrastra para girar y pellizca para acercar."
                         : mode == 2 ? "Modelo del escaneo original del LiDAR."
                         : "Plano con las medidas actuales (incluye tus correcciones). Cuadrícula de 1 m.")
                }
                if !furniture.isEmpty {
                    Section("Muebles") {
                        ForEach(furniture) { f in
                            HStack {
                                Text(f.kind)
                                Spacer()
                                Text("\(Int(f.w)) × \(Int(f.d)) × \(Int(f.h)) cm").foregroundStyle(.secondary)
                            }
                        }
                        .onDelete { idx in
                            let ids = Set(idx.map { furniture[$0].id })
                            store.data.furniture.removeAll { ids.contains($0.id) }
                        }
                    }
                }
                Section("Racks") {
                    if racks.isEmpty { Text("Sin racks").foregroundStyle(.secondary) }
                    ForEach(racks) { r in
                        HStack {
                            Text(r.code).bold()
                            Spacer()
                            Text("\(Int(r.w)) × \(Int(r.d)) × \(Int(r.totalHeight)) cm").foregroundStyle(.secondary)
                        }
                    }
                }
            }
            .navigationTitle(z.name)
            .navigationBarTitleDisplayMode(.inline)
            .quickLookPreview($fullScreen)
            .toolbar {
                Button { calibrating = true } label: { Label("Calibrar", systemImage: "ruler") }
            }
            .sheet(isPresented: $calibrating) { CalibrateView(zoneId: z.id) }
        } else {
            ContentUnavailableView("Pieza eliminada", systemImage: "trash")
        }
    }
}

// MARK: - Calibración de una pieza con una medida real

struct CalibrateView: View {
    @EnvironmentObject var store: Store
    @Environment(\.dismiss) var dismiss
    let zoneId: String
    @State var refIndex = 0
    @State var real: Double?
    @State var arTask: ARTask?

    struct Ref { let name: String; let value: Double; let wall: Int? }

    var refs: [Ref] {
        guard let z = store.zone(zoneId) else { return [] }
        var out = [Ref(name: "Ancho total de la pieza", value: z.w, wall: nil),
                   Ref(name: "Largo total de la pieza", value: z.d, wall: nil)]
        for (i, w) in z.walls.enumerated() {
            let dx = w.x2 - w.x1, dy = w.y2 - w.y1
            out.append(Ref(name: "Muro \(i + 1)", value: (dx * dx + dy * dy).squareRoot().rounded(), wall: i))
        }
        for r in store.racks(in: zoneId) { out.append(Ref(name: "Frente de \(r.code)", value: r.w, wall: nil)) }
        return out
    }

    var body: some View {
        NavigationStack {
            Form {
                if let z = store.zone(zoneId), !refs.isEmpty {
                    let ref = refs[min(refIndex, refs.count - 1)]
                    Section {
                        PlanPreview(roomW: z.w, roomD: z.d, walls: z.walls, openings: z.openings,
                                    rects: store.racks(in: zoneId).map { r in
                                        PlanRect(id: r.id, x: r.x, y: r.y, w: r.footW, h: r.footD, rot: r.residual,
                                                 label: r.code, style: .rack)
                                    },
                                    highlightWall: ref.wall)
                            .frame(height: 220)
                        Picker("Medida de referencia", selection: $refIndex) {
                            ForEach(refs.indices, id: \.self) { i in
                                Text("\(refs[i].name) · \(Int(refs[i].value)) cm").tag(i)
                            }
                        }
                        LabeledContent("Según la app", value: "\(Int(ref.value)) cm")
                        LabeledContent("Medida real (cm)") {
                            TextField("ej. 452", value: $real, format: .number)
                                .keyboardType(.decimalPad)
                                .multilineTextAlignment(.trailing)
                                .frame(maxWidth: 120)
                        }
                        Button { arTask = ARTask(mode: .distance) } label: {
                            Label("Medirla con la huincha virtual (AR)", systemImage: "arkit")
                        }
                    } header: {
                        Text("Medida de control")
                    } footer: {
                        Text("Mide con huincha o medidor láser algo largo y fácil de medir (un muro completo es ideal; el muro elegido se marca en rojo). Lo más exacto es la huincha o el láser.")
                    }
                    if let real, real > 0, ref.value > 0 {
                        let f = real / ref.value
                        Section("Resultado") {
                            LabeledContent("Diferencia", value: "\(Int((real - ref.value).rounded())) cm (\(String(format: "%+.1f", (f - 1) * 100)) %)")
                            if abs(f - 1) < 0.005 {
                                Text("El escaneo coincide con la medida real (menos de 0,5 % de diferencia). No hace falta corregir.")
                                    .foregroundStyle(.green)
                            } else if f < 0.8 || f > 1.25 {
                                Text("La diferencia es demasiado grande para ser un error de escala. Revisa que sea la misma medida.")
                                    .foregroundStyle(.red)
                            } else {
                                Button("Aplicar corrección a toda la pieza") {
                                    store.scaleZone(zoneId, factor: f)
                                    dismiss()
                                }
                                Text("Ajusta en la misma proporción los muros, puertas, ventanas, racks y muebles de esta pieza. Hazlo antes de medir los racks con AR.")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                } else {
                    Text("Esta pieza no tiene medidas para comparar.").foregroundStyle(.secondary)
                }
            }
            .navigationTitle("Calibrar pieza")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Cerrar") { dismiss() } }
            .fullScreenCover(item: $arTask) { t in
                ARMeasureView(mode: t.mode, title: "Medida de control") { pts in
                    if pts.count >= 2 { real = ARMath.hdist(pts[0], pts[1]).rounded() }
                }
            }
        }
    }
}
