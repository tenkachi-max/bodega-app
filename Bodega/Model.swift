import Foundation

// Modelo de datos igual al de la app web (bodega3d.html): el mismo JSON se exporta e importa en ambos lados.
// Todas las medidas en centímetros.

struct Zone: Codable, Identifiable, Hashable {
    var id: String
    var name: String
    var x: Double
    var y: Double
    var w: Double
    var d: Double
}

struct Rack: Codable, Identifiable, Hashable {
    var id: String
    var code: String
    var zoneId: String
    var x: Double
    var y: Double
    var w: Double
    var d: Double
    var rot: Double
    var levels: String      // alturas libres por nivel, de abajo hacia arriba: "45,40,40"
    var shelfT: Double
    var kg: Double
}

struct Product: Codable, Identifiable, Hashable {
    var id: String
    var sku: String
    var name: String
    var cat: String
    var l: Double
    var w: Double
    var h: Double
    var units: Double
    var kg: Double
    var maxStack: Double
    var barcode: String
}

struct Placement: Codable, Identifiable, Hashable {
    var id: String
    var productId: String
    var rackId: String
    var level: Int
    var boxes: Int
}

struct Move: Codable, Hashable {
    var t: String
    var type: String        // "in" | "out"
    var productId: String
    var rackId: String
    var level: Int
    var boxes: Int
    var via: String
}

struct WarehouseData: Codable {
    var zones: [Zone] = []
    var racks: [Rack] = []
    var products: [Product] = []
    var placements: [Placement] = []
    var moves: [Move] = []
    var bg: JSONValue? = nil   // plano de fondo de la app web: se conserva tal cual
}

// MARK: - Lectura tolerante (la app web a veces guarda números como texto)

extension KeyedDecodingContainer {
    func num(_ key: Key, _ def: Double = 0) -> Double {
        if let v = try? decode(Double.self, forKey: key) { return v }
        if let s = try? decode(String.self, forKey: key),
           let v = Double(s.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".")) { return v }
        return def
    }
    func int(_ key: Key, _ def: Int = 0) -> Int {
        let v = num(key, Double(def))
        return v.isFinite ? Int(v.rounded()) : def
    }
    func str(_ key: Key, _ def: String = "") -> String {
        if let s = try? decode(String.self, forKey: key) { return s }
        if let v = try? decode(Double.self, forKey: key), v.isFinite {
            return v == v.rounded() ? String(Int(v)) : String(v)
        }
        return def
    }
}

extension Zone {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = c.str(.id); name = c.str(.name)
        x = c.num(.x); y = c.num(.y); w = c.num(.w); d = c.num(.d)
    }
}

extension Rack {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = c.str(.id); code = c.str(.code); zoneId = c.str(.zoneId)
        x = c.num(.x); y = c.num(.y); w = c.num(.w); d = c.num(.d); rot = c.num(.rot)
        levels = c.str(.levels); shelfT = c.num(.shelfT, 3); kg = c.num(.kg)
    }
}

extension Product {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = c.str(.id); sku = c.str(.sku); name = c.str(.name); cat = c.str(.cat, "Otro")
        l = c.num(.l); w = c.num(.w); h = c.num(.h)
        units = c.num(.units, 1); kg = c.num(.kg); maxStack = c.num(.maxStack, 99); barcode = c.str(.barcode)
    }
}

extension Placement {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = c.str(.id); productId = c.str(.productId); rackId = c.str(.rackId)
        level = c.int(.level); boxes = c.int(.boxes)
    }
}

extension Move {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        t = c.str(.t); type = c.str(.type); productId = c.str(.productId); rackId = c.str(.rackId)
        level = c.int(.level); boxes = c.int(.boxes); via = c.str(.via)
    }
}

extension WarehouseData {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        zones = (try? c.decode([Zone].self, forKey: .zones)) ?? []
        racks = (try? c.decode([Rack].self, forKey: .racks)) ?? []
        products = (try? c.decode([Product].self, forKey: .products)) ?? []
        placements = (try? c.decode([Placement].self, forKey: .placements)) ?? []
        moves = (try? c.decode([Move].self, forKey: .moves)) ?? []
        bg = try? c.decode(JSONValue.self, forKey: .bg)
    }
}

enum JSONValue: Codable, Hashable {
    case string(String), number(Double), bool(Bool), object([String: JSONValue]), array([JSONValue]), null

    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { self = .null }
        else if let b = try? c.decode(Bool.self) { self = .bool(b) }
        else if let n = try? c.decode(Double.self) { self = .number(n) }
        else if let s = try? c.decode(String.self) { self = .string(s) }
        else if let a = try? c.decode([JSONValue].self) { self = .array(a) }
        else { self = .object(try c.decode([String: JSONValue].self)) }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .string(let s): try c.encode(s)
        case .number(let n): try c.encode(n)
        case .bool(let b): try c.encode(b)
        case .object(let o): try c.encode(o)
        case .array(let a): try c.encode(a)
        case .null: try c.encodeNil()
        }
    }
}

// MARK: - Geometría

let verticalGap = 2.0   // holgura entre la caja más alta y la bandeja de arriba (igual que la web)

extension Rack {
    var levelHeights: [Double] {
        levels.split(whereSeparator: { $0 == "," || $0 == ";" || $0 == " " })
            .compactMap { Double($0) }
            .filter { $0 > 0 }
    }
    var totalHeight: Double { levelHeights.reduce(0, +) + Double(levelHeights.count + 1) * shelfT }
    var isRotated: Bool { Int(rot) == 90 }
    func loc(_ level: Int) -> String { "\(code)-N\(level + 1)" }
}

struct Orient {
    let colW: Double
    let depthB: Double
    let rows: Int
    let layers: Int
    var perCol: Int { rows * layers }
}

let categoryColors: [String: (Double, Double, Double)] = [
    "Narcotest": (0.90, 0.33, 0.29),
    "Test enfermedades": (0.23, 0.51, 0.96),
    "Medidor multifuncional": (0.06, 0.73, 0.51),
    "Alcoholímetro": (0.96, 0.62, 0.04),
    "Insumo / repuesto": (0.55, 0.36, 0.96),
]
