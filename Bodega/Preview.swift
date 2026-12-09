import SwiftUI
import SceneKit
import QuickLook

// MARK: - Plano 2D de una pieza con sus racks

struct PlanRect: Identifiable {
    let id: String
    var x: Double
    var y: Double
    var w: Double
    var h: Double
    var label: String
    var active: Bool
}

struct PlanPreview: View {
    var roomW: Double
    var roomD: Double
    var rects: [PlanRect]

    var body: some View {
        Canvas { ctx, size in
            guard roomW > 0, roomD > 0 else { return }
            let pad: CGFloat = 26
            let W = CGFloat(roomW), D = CGFloat(roomD)
            let s: CGFloat = min((size.width - 2 * pad) / W, (size.height - 2 * pad) / D)
            let room = CGRect(x: (size.width - W * s) / 2, y: (size.height - D * s) / 2,
                              width: W * s, height: D * s)

            ctx.fill(Path(room), with: .color(.gray.opacity(0.08)))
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
            ctx.stroke(grid, with: .color(.gray.opacity(0.25)), lineWidth: 0.5)
            ctx.stroke(Path(room), with: .color(.primary.opacity(0.75)), lineWidth: 2)

            for r in rects {
                let rr = CGRect(x: room.minX + CGFloat(r.x) * s, y: room.minY + CGFloat(r.y) * s,
                                width: CGFloat(r.w) * s, height: CGFloat(r.h) * s)
                ctx.fill(Path(rr), with: .color(r.active ? Color.blue.opacity(0.3) : Color.gray.opacity(0.12)))
                ctx.stroke(Path(rr), with: .color(r.active ? .blue : .gray),
                           style: StrokeStyle(lineWidth: 1.5, dash: r.active ? [] : [4, 3]))
                ctx.draw(Text(r.label).font(.system(size: 10, weight: .bold)).foregroundStyle(r.active ? Color.primary : Color.secondary),
                         at: CGPoint(x: rr.midX, y: rr.midY))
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

    var body: some View {
        if let z = store.zone(zoneId) {
            let racks = store.racks(in: z.id)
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
                        PlanPreview(roomW: z.w, roomD: z.d, rects: racks.map { r in
                            PlanRect(id: r.id, x: r.x, y: r.y,
                                     w: r.isRotated ? r.d : r.w, h: r.isRotated ? r.w : r.d,
                                     label: r.code, active: true)
                        })
                        .frame(height: 320)
                    }
                } footer: {
                    Text(mode == 1 ? "Armado con las medidas guardadas: racks, niveles y cajas con stock. Arrastra para girar y pellizca para acercar."
                         : mode == 2 ? "Modelo del escaneo original del LiDAR."
                         : "Plano con las medidas actuales (incluye tus correcciones). Cuadrícula de 1 m.")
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
        } else {
            ContentUnavailableView("Pieza eliminada", systemImage: "trash")
        }
    }
}
