import Foundation

enum ScanMode: String, CaseIterable, Identifiable {
    case entrada, salida, consulta
    var id: String { rawValue }
    var title: String {
        switch self {
        case .entrada: return "Entrada"
        case .salida: return "Salida"
        case .consulta: return "Consultar"
        }
    }
}

struct ScanMessage: Equatable {
    enum Kind { case ok, err, info }
    let id = UUID()
    var text: String
    var kind: Kind
}

struct ScanState {
    var mode: ScanMode = .entrada
    var boxesPerScan = 1
    var locRackId: String?
    var locLevel = 0
    var pendingProductId: String?
    var message: ScanMessage?
}

/// Guarda los datos en el iPhone (Documentos/bodega.json) y contiene la misma lógica de capacidad que la app web.
final class Store: ObservableObject {
    @Published var data = WarehouseData() { didSet { save() } }
    @Published var scan = ScanState()

    private let url: URL

    init() {
        url = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("bodega.json")
        if let raw = try? Data(contentsOf: url), let v = try? JSONDecoder().decode(WarehouseData.self, from: raw) {
            data = v
        }
    }

    private func save() {
        if let raw = try? JSONEncoder().encode(data) { try? raw.write(to: url, options: .atomic) }
    }

    /// Copia para compartir (AirDrop, correo, WhatsApp) e importar en la app web.
    func exportFile() -> URL {
        let out = FileManager.default.temporaryDirectory.appendingPathComponent("bodega3d-respaldo.json")
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let raw = try? enc.encode(data) { try? raw.write(to: out, options: .atomic) }
        return out
    }

    static func uid() -> String {
        String(UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(8)).lowercased()
    }

    // MARK: Búsquedas

    func zone(_ id: String) -> Zone? { data.zones.first { $0.id == id } }
    func rack(_ id: String) -> Rack? { data.racks.first { $0.id == id } }
    func product(_ id: String) -> Product? { data.products.first { $0.id == id } }
    func racks(in zoneId: String) -> [Rack] { data.racks.filter { $0.zoneId == zoneId } }
    func furniture(in zoneId: String) -> [Furniture] { data.furniture.filter { $0.zoneId == zoneId } }
    func placementsAt(_ r: Rack, _ li: Int) -> [Placement] { data.placements.filter { $0.rackId == r.id && $0.level == li } }

    // MARK: Capacidad (misma regla que la web)

    func orient(_ r: Rack, _ li: Int, _ p: Product) -> Orient? {
        let hs = r.levelHeights
        guard li >= 0, li < hs.count, p.l > 0, p.w > 0, p.h > 0, r.d > 0 else { return nil }
        let stack = p.maxStack > 0 ? Int(min(p.maxStack, 999)) : 999
        let fit = (hs[li] - verticalGap) / p.h
        let layers = min(fit.isFinite ? Int(max(0, min(fit, 999)).rounded(.down)) : 0, stack)
        var best: Orient?
        var bestRatio = 0.0
        for (a, b) in [(p.l, p.w), (p.w, p.l)] {
            let rows = Int(min(r.d / b, 999).rounded(.down))
            if rows < 1 || layers < 1 || a > r.w { continue }
            let ratio = Double(rows * layers) / a
            if best == nil || ratio > bestRatio {
                best = Orient(colW: a, depthB: b, rows: rows, layers: layers)
                bestRatio = ratio
            }
        }
        return best
    }

    func widthOf(_ x: Placement, in r: Rack) -> Double {
        guard let p = product(x.productId), let o = orient(r, x.level, p) else { return 0 }
        return (Double(x.boxes) / Double(o.perCol)).rounded(.up) * o.colW
    }

    func usedWidth(_ r: Rack, _ li: Int, except: String? = nil) -> Double {
        placementsAt(r, li).filter { $0.id != except }.reduce(0) { $0 + widthOf($1, in: r) }
    }

    func usedKg(_ r: Rack, _ li: Int, except: String? = nil) -> Double {
        placementsAt(r, li).filter { $0.id != except }.reduce(0) { $0 + Double($1.boxes) * (product($1.productId)?.kg ?? 0) }
    }

    func capacity(_ r: Rack, _ li: Int, _ p: Product, except: String? = nil) -> Int {
        guard let o = orient(r, li, p) else { return 0 }
        let free = max(0, r.w - usedWidth(r, li, except: except))
        var mx = Int((free / o.colW).rounded(.down)) * o.perCol
        if r.kg > 0 && p.kg > 0 {
            let byKg = (r.kg - usedKg(r, li, except: except)) / p.kg
            mx = min(mx, Int(max(0, byKg).rounded(.down)))
        }
        return max(0, mx)
    }

    func levelOcc(_ r: Rack, _ li: Int) -> Double { r.w > 0 ? min(1, usedWidth(r, li) / r.w) : 0 }

    func rackOcc(_ r: Rack) -> Double {
        let n = r.levelHeights.count
        guard n > 0 else { return 0 }
        return (0..<n).map { levelOcc(r, $0) }.reduce(0, +) / Double(n)
    }

    // MARK: Movimientos

    private static let iso: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()

    private func logMove(_ type: String, _ pid: String, _ rid: String, _ li: Int, _ n: Int, _ via: String) {
        data.moves.insert(Move(t: Store.iso.string(from: Date()), type: type, productId: pid, rackId: rid, level: li, boxes: n, via: via), at: 0)
        if data.moves.count > 5000 { data.moves.removeLast(data.moves.count - 5000) }
    }

    func moveDate(_ m: Move) -> Date? { Store.iso.date(from: m.t) }

    @discardableResult
    func addBoxes(rackId: String, level li: Int, productId: String, n: Int, via: String) -> (ok: Bool, msg: String) {
        guard let r = rack(rackId), let p = product(productId) else { return (false, "No se encontró el rack o el producto.") }
        let idx = data.placements.firstIndex { $0.rackId == rackId && $0.level == li && $0.productId == productId }
        let have = idx.map { data.placements[$0].boxes } ?? 0
        let cap = capacity(r, li, p, except: idx.map { data.placements[$0].id })
        if have + n > cap {
            return (false, "En \(r.loc(li)) caben como máximo \(cap) cajas de \(p.sku)\(have > 0 ? " (ya hay \(have))" : "").")
        }
        if let i = idx { data.placements[i].boxes += n }
        else { data.placements.append(Placement(id: Store.uid(), productId: productId, rackId: rackId, level: li, boxes: n)) }
        logMove("in", productId, rackId, li, n, via)
        return (true, "+\(n) caja\(n > 1 ? "s" : "") \(p.sku) → \(r.loc(li)) (ahora \(have + n))")
    }

    @discardableResult
    func removeBoxes(rackId: String, level li: Int, productId: String, n: Int, via: String) -> (ok: Bool, msg: String) {
        guard let r = rack(rackId), let p = product(productId) else { return (false, "No se encontró el rack o el producto.") }
        guard let i = data.placements.firstIndex(where: { $0.rackId == rackId && $0.level == li && $0.productId == productId }) else {
            return (false, "No hay \(p.sku) en \(r.loc(li)).")
        }
        let have = data.placements[i].boxes
        if have < n { return (false, "En \(r.loc(li)) sólo hay \(have) cajas de \(p.sku).") }
        if have == n { data.placements.remove(at: i) } else { data.placements[i].boxes -= n }
        logMove("out", productId, rackId, li, n, via)
        return (true, "−\(n) caja\(n > 1 ? "s" : "") \(p.sku) de \(r.loc(li)) (quedan \(have - n))")
    }

    // MARK: Lectura de códigos (misma lógica que la pestaña Escanear de la web)

    /// Normaliza: sin tildes, mayúsculas, y corrige el ' que sale en vez de - con lectores en teclado inglés.
    static func norm(_ s: String) -> String {
        s.folding(options: [.diacriticInsensitive], locale: Locale(identifier: "es_CL"))
            .replacingOccurrences(of: "'", with: "-")
            .replacingOccurrences(of: "’", with: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .uppercased()
    }

    func findLoc(_ code: String) -> (rack: Rack, level: Int)? {
        let c = Store.norm(code)
        guard let range = c.range(of: "-N", options: .backwards), let n = Int(c[range.upperBound...]) else { return nil }
        let rc = String(c[..<range.lowerBound])
        guard let r = data.racks.first(where: { Store.norm($0.code) == rc }), n >= 1, n <= r.levelHeights.count else { return nil }
        return (r, n - 1)
    }

    func findProduct(_ code: String) -> Product? {
        let c = Store.norm(code)
        return data.products.first { !$0.barcode.isEmpty && Store.norm($0.barcode) == c }
            ?? data.products.first { Store.norm($0.sku) == c }
    }

    func handleScan(_ raw: String) {
        let code = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !code.isEmpty else { return }
        var s = scan
        let n = max(1, s.boxesPerScan)
        func say(_ text: String, _ kind: ScanMessage.Kind) { s.message = ScanMessage(text: text, kind: kind) }

        if let loc = findLoc(code) {
            let r = loc.rack, li = loc.level
            s.locRackId = r.id
            s.locLevel = li
            if s.mode == .consulta {
                let items = placementsAt(r, li).compactMap { x in product(x.productId).map { "\($0.sku) × \(x.boxes)" } }
                say("\(r.loc(li)): \(items.isEmpty ? "vacío" : items.joined(separator: ", ")). Libre \(Int(r.w - usedWidth(r, li))) de \(Int(r.w)) cm.", .info)
            } else if let pid = s.pendingProductId {
                s.pendingProductId = nil
                let res = s.mode == .entrada
                    ? addBoxes(rackId: r.id, level: li, productId: pid, n: n, via: "iPhone")
                    : removeBoxes(rackId: r.id, level: li, productId: pid, n: n, via: "iPhone")
                say(res.msg, res.ok ? .ok : .err)
            } else {
                say("Ubicación \(r.loc(li)) activa. Escanea los productos (\(n) caja\(n > 1 ? "s" : "") por lectura).", .info)
            }
        } else if let p = findProduct(code) {
            let pls = data.placements.filter { $0.productId == p.id }
            let places = pls.compactMap { x in rack(x.rackId).map { "\($0.loc(x.level)) (\(x.boxes))" } }
            if s.mode == .consulta {
                say("\(p.sku) — \(p.name): \(places.isEmpty ? "sin stock ubicado" : places.joined(separator: ", "))", .info)
            } else if let rid = s.locRackId, rack(rid) != nil {
                let res = s.mode == .entrada
                    ? addBoxes(rackId: rid, level: s.locLevel, productId: p.id, n: n, via: "iPhone")
                    : removeBoxes(rackId: rid, level: s.locLevel, productId: p.id, n: n, via: "iPhone")
                say(res.msg, res.ok ? .ok : .err)
            } else if s.mode == .salida && pls.count == 1 {
                let res = removeBoxes(rackId: pls[0].rackId, level: pls[0].level, productId: p.id, n: n, via: "iPhone")
                say(res.msg, res.ok ? .ok : .err)
            } else if s.mode == .salida && pls.isEmpty {
                say("No hay stock ubicado de \(p.sku).", .err)
            } else {
                s.pendingProductId = p.id
                say(s.mode == .entrada
                    ? "\(p.sku) leído. Ahora escanea la ubicación de destino."
                    : "\(p.sku) está en \(places.joined(separator: ", ")). Escanea la ubicación de donde lo sacas.", .info)
            }
        } else {
            say("Código no reconocido: «\(code)». Regístralo como código de barras del producto en la app web.", .err)
        }
        scan = s
    }

    // MARK: Edición

    // MARK: Correcciones medidas con AR

    /// Reemplaza las alturas libres de los niveles por las medidas con AR.
    func applyLevels(rackId: String, heights: [Double]) {
        guard let i = data.racks.firstIndex(where: { $0.id == rackId }), !heights.isEmpty else { return }
        data.racks[i].levels = heights.map { String(Int($0.rounded())) }.joined(separator: ",")
    }

    /// Cambia frente y fondo manteniendo el centro del rack en el mismo lugar.
    func applyRackSize(rackId: String, w: Double, d: Double) {
        guard let i = data.racks.firstIndex(where: { $0.id == rackId }), w > 0, d > 0 else { return }
        var r = data.racks[i]
        let cx = r.centerX, cy = r.centerY
        r.w = w.rounded(); r.d = d.rounded()
        r.x = (cx - r.footW / 2).rounded()
        r.y = (cy - r.footD / 2).rounded()
        data.racks[i] = r
    }

    /// Escala en planta toda una pieza (muros, aberturas, racks y muebles) según una medida real de control.
    func scaleZone(_ zoneId: String, factor f: Double) {
        guard f > 0.5, f < 2, let zi = data.zones.firstIndex(where: { $0.id == zoneId }) else { return }
        var nd = data
        var z = nd.zones[zi]
        z.w = (z.w * f).rounded(); z.d = (z.d * f).rounded()
        z.walls = z.walls.map { WallSeg(x1: ($0.x1 * f).rounded(), y1: ($0.y1 * f).rounded(),
                                        x2: ($0.x2 * f).rounded(), y2: ($0.y2 * f).rounded(), h: $0.h) }
        z.openings = z.openings.map { Opening(type: $0.type, x1: ($0.x1 * f).rounded(), y1: ($0.y1 * f).rounded(),
                                              x2: ($0.x2 * f).rounded(), y2: ($0.y2 * f).rounded(), h: $0.h, z0: $0.z0) }
        nd.zones[zi] = z
        for i in nd.racks.indices where nd.racks[i].zoneId == zoneId {
            let r = nd.racks[i]
            let cx = r.centerX * f, cy = r.centerY * f
            nd.racks[i].w = (r.w * f).rounded(); nd.racks[i].d = (r.d * f).rounded()
            nd.racks[i].x = (cx - nd.racks[i].footW / 2).rounded()
            nd.racks[i].y = (cy - nd.racks[i].footD / 2).rounded()
        }
        for i in nd.furniture.indices where nd.furniture[i].zoneId == zoneId {
            let o = nd.furniture[i]
            let cx = o.centerX * f, cy = o.centerY * f
            nd.furniture[i].w = (o.w * f).rounded(); nd.furniture[i].d = (o.d * f).rounded()
            nd.furniture[i].x = (cx - nd.furniture[i].footW / 2).rounded()
            nd.furniture[i].y = (cy - nd.furniture[i].footD / 2).rounded()
        }
        data = nd
    }

    func updateRack(_ r: Rack) {
        if let i = data.racks.firstIndex(where: { $0.id == r.id }) { data.racks[i] = r }
    }

    func deleteRack(_ id: String) {
        data.placements.removeAll { $0.rackId == id }
        data.racks.removeAll { $0.id == id }
    }

    func deleteZone(_ id: String) {
        let ids = Set(racks(in: id).map(\.id))
        data.placements.removeAll { ids.contains($0.rackId) }
        data.racks.removeAll { ids.contains($0.id) }
        data.furniture.removeAll { $0.zoneId == id }
        data.zones.removeAll { $0.id == id }
        try? FileManager.default.removeItem(at: Store.modelURL(zoneId: id))
    }

    // MARK: Modelos 3D de los escaneos (Documentos/escaneos/<zona>.usdz)

    static func modelURL(zoneId: String) -> URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("escaneos", isDirectory: true)
            .appendingPathComponent("\(zoneId).usdz")
    }

    func hasModel(zoneId: String) -> Bool { FileManager.default.fileExists(atPath: Store.modelURL(zoneId: zoneId).path) }

    func saveModel(from src: URL, zoneId: String) {
        let dst = Store.modelURL(zoneId: zoneId)
        let fm = FileManager.default
        try? fm.createDirectory(at: dst.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? fm.removeItem(at: dst)
        do { try fm.moveItem(at: src, to: dst) } catch { try? fm.copyItem(at: src, to: dst) }
        objectWillChange.send()
    }

    /// Crea una zona con su forma, puertas, ventanas, racks y muebles detectados. Devuelve el id de la zona.
    @discardableResult
    func addScannedRoom(_ res: RoomScanResult, name: String, prefix: String) -> String {
        let bottom = data.zones.map { $0.y + $0.d }.max()
        var zone = Zone(id: Store.uid(), name: name.trimmingCharacters(in: .whitespaces),
                        x: 0, y: bottom.map { $0 + 50 } ?? 0, w: res.w, d: res.d)
        zone.walls = res.walls
        zone.openings = res.openings
        var newData = data
        newData.zones.append(zone)
        let pre = prefix.trimmingCharacters(in: .whitespaces).isEmpty ? "Z\(newData.zones.count)" : Store.norm(prefix)
        var n = 1
        for o in res.objects {
            switch o.use {
            case .ignore:
                continue
            case .furniture:
                newData.furniture.append(Furniture(id: Store.uid(), zoneId: zone.id, kind: o.kind,
                                                   x: o.x, y: o.y, w: o.w, d: o.d, h: o.h, rot: o.rot))
            case .rack:
                var code = ""
                repeat {
                    code = "\(pre)-R\(n < 10 ? "0" : "")\(n)"
                    n += 1
                } while newData.racks.contains(where: { Store.norm($0.code) == code })
                let shelfT = 3.0
                let count = max(1, min(8, Int((o.h / 40).rounded(.down))))
                let each = max(10, ((o.h - Double(count + 1) * shelfT) / Double(count)).rounded(.down))
                newData.racks.append(Rack(
                    id: Store.uid(), code: code, zoneId: zone.id,
                    x: o.x, y: o.y, w: o.w, d: o.d, rot: o.rot,
                    levels: Array(repeating: String(Int(each)), count: count).joined(separator: ","),
                    shelfT: shelfT, kg: 0))
            }
        }
        data = newData
        return zone.id
    }
}
