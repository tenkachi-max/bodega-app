import SwiftUI
import SceneKit

/// Modelo 3D armado con las medidas guardadas: piezas (piso y muros), racks con sus bandejas
/// y las cajas de cada producto ubicadas igual que en la app web. Funciona para cualquier pieza,
/// aunque se haya escaneado antes de guardar modelos o se haya creado en la web.
enum WarehouseScene {
    static let cm = 0.01   // 1 unidad de SceneKit = 1 metro

    static func v(_ x: Double, _ y: Double, _ z: Double) -> SCNVector3 { SCNVector3(Float(x), Float(y), Float(z)) }

    static func box(_ w: Double, _ h: Double, _ l: Double, _ color: UIColor, transparency: CGFloat = 1) -> SCNBox {
        let b = SCNBox(width: CGFloat(max(w, 0.001)), height: CGFloat(max(h, 0.001)), length: CGFloat(max(l, 0.001)), chamferRadius: 0)
        let m = SCNMaterial()
        m.diffuse.contents = color
        m.transparency = transparency
        b.materials = [m]
        return b
    }

    static func node(_ g: SCNGeometry, at p: SCNVector3) -> SCNNode {
        let n = SCNNode(geometry: g)
        n.position = p
        return n
    }

    static func uiColor(_ cat: String) -> UIColor {
        let c = categoryColors[cat] ?? (0.42, 0.45, 0.5)
        return UIColor(red: CGFloat(c.0), green: CGFloat(c.1), blue: CGFloat(c.2), alpha: 1)
    }

    /// Texto que siempre mira a la cámara. `size` es la altura aproximada en metros.
    static func label(_ text: String, size: Double) -> SCNNode {
        let t = SCNText(string: text, extrusionDepth: 0.5)
        t.font = UIFont.systemFont(ofSize: 10, weight: .bold)
        t.flatness = 0.2
        t.firstMaterial?.diffuse.contents = UIColor.darkGray
        let n = SCNNode(geometry: t)
        let (minB, maxB) = n.boundingBox
        n.pivot = SCNMatrix4MakeTranslation((maxB.x - minB.x) / 2 + minB.x, 0, 0)
        let s = Float(size / 10)
        n.scale = SCNVector3(s, s, s)
        let holder = SCNNode()
        holder.addChildNode(n)
        holder.constraints = [SCNBillboardConstraint()]
        return holder
    }

    static func rackNode(_ store: Store, _ r: Rack) -> SCNNode {
        let g = SCNNode()
        let hs = r.levelHeights
        let sh = max(r.shelfT, 1)
        let H = r.totalHeight

        let post = box(4 * cm, H * cm, 4 * cm, UIColor(white: 0.35, alpha: 1))
        for (px, pz) in [(2.0, 2.0), (r.w - 2, 2.0), (2.0, r.d - 2), (r.w - 2, r.d - 2)] {
            g.addChildNode(node(post, at: v(px * cm, H / 2 * cm, pz * cm)))
        }
        let board = box(r.w * cm, sh * cm, r.d * cm, UIColor(white: 0.8, alpha: 1))
        var base = 0.0
        for i in 0...hs.count {
            g.addChildNode(node(board, at: v(r.w / 2 * cm, (base + sh / 2) * cm, r.d / 2 * cm)))
            if i < hs.count { base += sh + hs[i] }
        }

        // Cajas: columnas a lo ancho, filas hacia el fondo y capas hacia arriba (misma regla que la web)
        for li in hs.indices {
            let floorY = sh + hs[..<li].reduce(0.0) { $0 + $1 + sh }
            var u0 = 0.0
            for x in store.placementsAt(r, li) {
                guard let p = store.product(x.productId), let o = store.orient(r, li, p) else { continue }
                let geo = box((o.colW - 0.8) * cm, (p.h - 0.8) * cm, (o.depthB - 0.8) * cm, uiColor(p.cat))
                for k in 0..<min(x.boxes, 2000) {
                    let col = k / o.perCol, rem = k % o.perCol
                    let layer = rem / o.rows, row = rem % o.rows
                    let px = u0 + Double(col) * o.colW + o.colW / 2
                    let py = floorY + Double(layer) * p.h + p.h / 2
                    let pz = r.d - (Double(row) * o.depthB + o.depthB / 2)
                    g.addChildNode(node(geo, at: v(px * cm, py * cm, pz * cm)))
                }
                u0 += (Double(x.boxes) / Double(o.perCol)).rounded(.up) * o.colW
            }
        }

        let lbl = label(r.code, size: 0.12)
        lbl.position = v(r.w / 2 * cm, (H + 14) * cm, r.d / 2 * cm)
        g.addChildNode(lbl)

        return place(g, r)
    }

    /// Ubica un nodo armado en coordenadas de esquina (0…w, 0…d) girándolo en su centro, igual que la web.
    static func place(_ g: SCNNode, _ f: Footprint) -> SCNNode {
        let holder = SCNNode()
        g.position = v(-f.w / 2 * cm, 0, -f.d / 2 * cm)
        holder.addChildNode(g)
        holder.position = v(f.centerX * cm, 0, f.centerY * cm)
        holder.eulerAngles.y = Float(-f.rot * .pi / 180)
        return holder
    }

    static func furnitureNode(_ f: Furniture) -> SCNNode {
        let g = SCNNode()
        let h = max(f.h, 5)
        g.addChildNode(node(box(f.w * cm, h * cm, f.d * cm, UIColor(white: 0.45, alpha: 1), transparency: 0.55),
                            at: v(f.w / 2 * cm, h / 2 * cm, f.d / 2 * cm)))
        let lbl = label(f.kind, size: 0.08)
        lbl.position = v(f.w / 2 * cm, (h + 10) * cm, f.d / 2 * cm)
        g.addChildNode(lbl)
        return place(g, f)
    }

    /// Panel delgado a lo largo de un segmento del plano (muro, puerta o ventana).
    static func segmentNode(x1: Double, y1: Double, x2: Double, y2: Double, height: Double, bottom: Double,
                            thickness: Double, color: UIColor, transparency: CGFloat) -> SCNNode {
        let dx = x2 - x1, dy = y2 - y1
        let len = (dx * dx + dy * dy).squareRoot()
        let n = node(box(len * cm, height * cm, thickness, color, transparency: transparency),
                     at: v((x1 + x2) / 2 * cm, (bottom + height / 2) * cm, (y1 + y2) / 2 * cm))
        n.eulerAngles.y = Float(-atan2(dy, dx))
        return n
    }

    static func build(store: Store, zones: [Zone]) -> (scene: SCNScene, camera: SCNNode) {
        let scene = SCNScene()
        scene.background.contents = UIColor.secondarySystemBackground
        var minX = Double.infinity, minZ = Double.infinity, maxX = -Double.infinity, maxZ = -Double.infinity
        let wallH = 2.4, t = 0.04
        let wallColor = UIColor(white: 0.55, alpha: 1)

        for z in zones {
            let zn = SCNNode()
            zn.position = v(z.x * cm, 0, z.y * cm)
            let W = z.w * cm, D = z.d * cm
            zn.addChildNode(node(box(W, 0.01, D, UIColor(white: 0.96, alpha: 1)), at: v(W / 2, -0.005, D / 2)))
            if z.walls.isEmpty {
                zn.addChildNode(node(box(W, wallH, t, wallColor, transparency: 0.18), at: v(W / 2, wallH / 2, 0)))
                zn.addChildNode(node(box(W, wallH, t, wallColor, transparency: 0.18), at: v(W / 2, wallH / 2, D)))
                zn.addChildNode(node(box(t, wallH, D, wallColor, transparency: 0.18), at: v(0, wallH / 2, D / 2)))
                zn.addChildNode(node(box(t, wallH, D, wallColor, transparency: 0.18), at: v(W, wallH / 2, D / 2)))
            } else {
                for w in z.walls {
                    zn.addChildNode(segmentNode(x1: w.x1, y1: w.y1, x2: w.x2, y2: w.y2, height: max(w.h, 1), bottom: 0,
                                                thickness: t, color: wallColor, transparency: 0.18))
                }
            }
            for o in z.openings {
                let color = o.type == "door" ? UIColor.systemOrange : o.type == "window" ? UIColor.systemCyan : UIColor.systemPurple
                zn.addChildNode(segmentNode(x1: o.x1, y1: o.y1, x2: o.x2, y2: o.y2, height: max(o.h, 1), bottom: o.z0,
                                            thickness: t * 1.6, color: color, transparency: 0.5))
            }
            for f in store.furniture(in: z.id) { zn.addChildNode(furnitureNode(f)) }
            let name = label(z.name, size: 0.22)
            name.position = v(W / 2, wallH + 0.25, D / 2)
            zn.addChildNode(name)
            for r in store.racks(in: z.id) { zn.addChildNode(rackNode(store, r)) }
            scene.rootNode.addChildNode(zn)

            minX = min(minX, z.x * cm); maxX = max(maxX, (z.x + z.w) * cm)
            minZ = min(minZ, z.y * cm); maxZ = max(maxZ, (z.y + z.d) * cm)
        }

        let cam = SCNNode()
        let camera = SCNCamera()
        camera.zNear = 0.05
        camera.zFar = 500
        cam.camera = camera
        if minX.isFinite {
            let cx = (minX + maxX) / 2, cz = (minZ + maxZ) / 2
            let size = max(maxX - minX, maxZ - minZ, 2)
            cam.position = v(cx, size * 0.9, cz + size * 1.05)
            cam.look(at: v(cx, 0, cz))
        } else {
            cam.position = v(0, 3, 5)
            cam.look(at: v(0, 0, 0))
        }
        scene.rootNode.addChildNode(cam)
        return (scene, cam)
    }
}

struct WarehouseSceneView: View {
    @EnvironmentObject var store: Store
    /// nil = toda la bodega
    var zoneIds: [String]?
    @State var built: (scene: SCNScene, camera: SCNNode)?

    var body: some View {
        Group {
            if let built {
                SceneView(scene: built.scene, pointOfView: built.camera,
                          options: [.allowsCameraControl, .autoenablesDefaultLighting])
            } else {
                ProgressView()
            }
        }
        .onAppear {
            let zones = zoneIds.map { ids in store.data.zones.filter { ids.contains($0.id) } } ?? store.data.zones
            built = WarehouseScene.build(store: store, zones: zones)
        }
    }
}

/// Toda la bodega en 3D (pestaña Bodega).
struct WarehouseSceneScreen: View {
    @Environment(\.dismiss) var dismiss

    var body: some View {
        NavigationStack {
            WarehouseSceneView(zoneIds: nil)
                .ignoresSafeArea(edges: .bottom)
                .navigationTitle("Bodega en 3D")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { Button("Cerrar") { dismiss() } }
        }
    }
}
