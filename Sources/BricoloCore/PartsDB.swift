import Foundation
import SQLite3

public enum PieceKind: String, Sendable, Hashable { case brick, plate, shape }

public struct PieceDef: Hashable, Sendable {
    public let ref: String
    public let name: String
    public let kind: PieceKind
    public let studsX: Int      // tenons selon l'axe X de LDraw
    public let studsZ: Int
    public let height: Int      // en plaques (brique = 3, plaque = 1)
    public let colorCount: Int
}

public struct ColorDef: Hashable, Sendable {
    public let id: Int
    public let name: String
    public let rgb: RGB8
    public let ldrawCode: Int?
    public let popularity: Int
    public var lab: Lab { rgb.lab }
    public static func == (a: ColorDef, b: ColorDef) -> Bool { a.id == b.id }
    public func hash(into h: inout Hasher) { h.combine(id) }
    /// Code couleur à écrire dans un fichier LDraw (couleur directe si pas de code officiel).
    public var ldrawColorToken: String {
        if let c = ldrawCode { return String(c) }
        return "0x2" + String(format: "%06X", rgb.packed)
    }
}

public struct PieceChoice: Sendable {
    public let ref: String
    public let studsX: Int
    public let studsZ: Int
}

/// Pièce non rectangulaire (pente, courbe, cône, cale…) : empreinte, occupation en sous-voxels et maillage LDraw.
/// Chaque case (un tenon × une plaque) est découpée en 4 × 4 × 2 sous-cases tenues dans un masque de 32 bits :
/// bit = (sy × 4 + sz) × 4 + sx, sy = 0 pour la moitié haute. `occ` est indexé (couche depuis le haut × d + z) × w + x.
public struct ShapeDef: Sendable {
    public let ref: String, name: String
    public let w: Int, d: Int, h: Int
    public let cx: Double, cz: Double, ytop: Double   // centre de l'empreinte et plan du dessus, dans le repère LDraw de la pièce
    public let occ: [UInt32]
    public let mesh: [Float]            // triangles x y z, repère de la pièce centré sur l'empreinte, y vers le bas depuis le dessus
    public var triangleCount: Int { mesh.count / 9 }

    /// Matrice LDraw (ligne par ligne) d'un quart de tour `r` autour de la verticale.
    public static func matrix(_ r: Int) -> [Double] {
        switch r {
        case 1: return [0, 0, 1, 0, 1, 0, -1, 0, 0]
        case 2: return [-1, 0, 0, 0, 1, 0, 0, 0, -1]
        case 3: return [0, 0, -1, 0, 1, 0, 1, 0, 0]
        default: return [1, 0, 0, 0, 1, 0, 0, 0, 1]
        }
    }
}

public enum PartsDatabaseError: Error { case notFound, open(String) }

/// Base de pièces embarquée (SQLite, lecture seule). Aucun accès réseau.
public final class PartsDatabase: @unchecked Sendable {
    public private(set) var pieces: [String: PieceDef] = [:]
    public private(set) var colors: [Int: ColorDef] = [:]
    /// couleurs disponibles par pièce
    public private(set) var colorsOfPiece: [String: Set<Int>] = [:]
    public private(set) var elementIDs: [String: String] = [:]   // "ref|colorId"
    public private(set) var meta: [String: String] = [:]
    public private(set) var shapes: [ShapeDef] = []
    public private(set) var shapeByRef: [String: ShapeDef] = [:]
    /// kind → colorId → (min,max) clé → pièce
    private var sizeTable: [PieceKind: [Int: [Int: PieceChoice]]] = [:]

    public static func locate() -> URL? {
        var candidates: [URL] = []
        if let r = Bundle.main.resourceURL { candidates.append(r.appendingPathComponent("parts.sqlite")) }
        if let env = ProcessInfo.processInfo.environment["BRICOLO_DB"] { candidates.append(URL(fileURLWithPath: env)) }
        let here = URL(fileURLWithPath: #filePath)   // …/Sources/BricoloCore/PartsDB.swift
        candidates.append(here.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Resources/parts.sqlite"))
        return candidates.first { FileManager.default.fileExists(atPath: $0.path) }
    }

    public convenience init() throws {
        guard let u = PartsDatabase.locate() else { throw PartsDatabaseError.notFound }
        try self.init(url: u)
    }

    public init(url: URL) throws {
        var db: OpaquePointer?
        guard sqlite3_open_v2(url.path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK, let db else {
            throw PartsDatabaseError.open(url.path)
        }
        defer { sqlite3_close(db) }
        func rows(_ sql: String, _ f: (OpaquePointer) -> Void) {
            var st: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &st, nil) == SQLITE_OK, let st else { return }
            defer { sqlite3_finalize(st) }
            while sqlite3_step(st) == SQLITE_ROW { f(st) }
        }
        func s(_ st: OpaquePointer, _ i: Int32) -> String {
            sqlite3_column_text(st, i).map { String(cString: $0) } ?? ""
        }
        rows("SELECT key,value FROM meta") { self.meta[s($0, 0)] = s($0, 1) }
        rows("SELECT id,name,rgb,ldraw_code,popularity FROM colors") { st in
            let id = Int(sqlite3_column_int(st, 0))
            let code: Int? = sqlite3_column_type(st, 3) == SQLITE_NULL ? nil : Int(sqlite3_column_int(st, 3))
            self.colors[id] = ColorDef(id: id, name: s(st, 1), rgb: RGB8(hex: s(st, 2)) ?? RGB8(r: 128, g: 128, b: 128),
                                       ldrawCode: code, popularity: Int(sqlite3_column_int(st, 4)))
        }
        rows("SELECT ref,color_id,element_id FROM piece_colors") { st in
            let ref = s(st, 0), c = Int(sqlite3_column_int(st, 1))
            self.colorsOfPiece[ref, default: []].insert(c)
            self.elementIDs["\(ref)|\(c)"] = s(st, 2)
        }
        rows("SELECT ref,name,kind,studs_x,studs_y,height_plates FROM pieces") { st in
            let ref = s(st, 0)
            self.pieces[ref] = PieceDef(ref: ref, name: s(st, 1), kind: PieceKind(rawValue: s(st, 2)) ?? .plate,
                                        studsX: Int(sqlite3_column_int(st, 3)), studsZ: Int(sqlite3_column_int(st, 4)),
                                        height: Int(sqlite3_column_int(st, 5)),
                                        colorCount: self.colorsOfPiece[ref]?.count ?? 0)
        }
        rows("SELECT s.ref,p.name,s.w,s.d,s.h,s.occ,s.mesh,s.cx,s.cz,s.ytop FROM shapes s JOIN pieces p ON p.ref=s.ref") { st in
            func blob<T>(_ i: Int32, _ t: T.Type) -> [T] {
                guard let b = sqlite3_column_blob(st, i) else { return [] }
                let n = Int(sqlite3_column_bytes(st, i)) / MemoryLayout<T>.stride
                return Array(UnsafeBufferPointer(start: b.bindMemory(to: T.self, capacity: n), count: n))
            }
            let def = ShapeDef(ref: s(st, 0), name: s(st, 1), w: Int(sqlite3_column_int(st, 2)), d: Int(sqlite3_column_int(st, 3)),
                               h: Int(sqlite3_column_int(st, 4)), cx: sqlite3_column_double(st, 7), cz: sqlite3_column_double(st, 8),
                               ytop: sqlite3_column_double(st, 9), occ: blob(5, UInt32.self), mesh: blob(6, Float.self))
            if def.occ.count == def.w * def.d * def.h { self.shapes.append(def); self.shapeByRef[def.ref] = def }
        }
        // Table (type, couleur, taille) → pièce, en gardant la référence la plus déclinée en couleurs.
        for p in pieces.values.sorted(by: { ($0.colorCount, $1.ref) > ($1.colorCount, $0.ref) }) where p.kind != .shape {
            let key = min(p.studsX, p.studsZ) * 64 + max(p.studsX, p.studsZ)
            for c in colorsOfPiece[p.ref] ?? [] where sizeTable[p.kind, default: [:]][c, default: [:]][key] == nil {
                sizeTable[p.kind, default: [:]][c, default: [:]][key] = PieceChoice(ref: p.ref, studsX: p.studsX, studsZ: p.studsZ)
            }
        }
    }

    public static func sizeKey(_ a: Int, _ b: Int) -> Int { min(a, b) * 64 + max(a, b) }

    public func table(kind: PieceKind, color: Int) -> [Int: PieceChoice] { sizeTable[kind]?[color] ?? [:] }

    /// Couleurs utilisables pour construire (brique 1×1 et plaque 1×1 existent).
    public var buildableColors: [ColorDef] {
        let k = PartsDatabase.sizeKey(1, 1)
        return colors.values.filter { table(kind: .brick, color: $0.id)[k] != nil && table(kind: .plate, color: $0.id)[k] != nil }
            .sorted { $0.popularity > $1.popularity }
    }
}
