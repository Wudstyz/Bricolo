import Foundation

public struct BuildStep: Identifiable, Sendable {
    public var id: Int { index }
    public let index: Int
    public let layer: Int            // couche de 3 plaques (hauteur de brique)
    public let part: Int, parts: Int // sous-étape
    public let pieceIDs: [Int]
    public let minLevel: Int, maxLevel: Int
}

public struct PartLine: Identifiable, Sendable {
    public var id: String { "\(ref)|\(colorID)" }
    public let ref: String, name: String, colorID: Int, colorName: String, rgb: RGB8
    public let ldrawToken: String, elementID: String, quantity: Int
}

public enum Manual {
    /// Une étape = une couche de la hauteur d'une brique, découpée en sous-étapes si elle est trop chargée.
    public static func steps(for model: LegoModel, maxPieces: Int) -> [BuildStep] {
        var byLayer: [Int: [PlacedPiece]] = [:]
        for p in model.pieces { byLayer[p.level / 3, default: []].append(p) }
        var out = [BuildStep]()
        for layer in byLayer.keys.sorted() {
            let sorted = byLayer[layer]!.sorted { ($0.level, $0.z, $0.x) < ($1.level, $1.z, $1.x) }
            let chunks = stride(from: 0, to: sorted.count, by: max(1, maxPieces)).map { Array(sorted[$0..<min($0 + maxPieces, sorted.count)]) }
            for (i, c) in chunks.enumerated() {
                out.append(BuildStep(index: out.count, layer: layer, part: i + 1, parts: chunks.count, pieceIDs: c.map { $0.id },
                                     minLevel: c.map { $0.level }.min()!, maxLevel: c.map { $0.top }.max()!))
            }
        }
        return out
    }

    public static func partsList(for model: LegoModel, db: PartsDatabase, only ids: [Int]? = nil) -> [PartLine] {
        var counts: [String: (PlacedPiece, Int)] = [:]
        let set = ids.map(Set.init)
        for p in model.pieces where set == nil || set!.contains(p.id) {
            let k = "\(p.ref)|\(p.colorID)"
            counts[k] = (p, (counts[k]?.1 ?? 0) + 1)
        }
        return counts.values.compactMap { (p, n) -> PartLine? in
            guard let def = db.pieces[p.ref], let col = db.colors[p.colorID] else { return nil }
            return PartLine(ref: p.ref, name: def.name, colorID: col.id, colorName: col.name, rgb: col.rgb,
                            ldrawToken: col.ldrawColorToken, elementID: db.elementIDs["\(p.ref)|\(col.id)"] ?? "", quantity: n)
        }.sorted { ($1.quantity, $0.ref) < ($0.quantity, $1.ref) }
    }
}

public enum Exporter {
    /// Fichier LDraw (.ldr) ouvrable dans Studio, LeoCAD, LDView…
    public static func ldraw(model: LegoModel, steps: [BuildStep], db: PartsDatabase, title: String) -> String {
        var s = "0 \(title)\n0 Name: model.ldr\n0 Author: Bricolo\n0 !LICENSE Not redistributable : see parts library licences\n\n"
        let byID = Dictionary(uniqueKeysWithValues: model.pieces.map { ($0.id, $0) })
        for st in steps {
            for id in st.pieceIDs {
                let p = byID[id]!
                guard let c = db.colors[p.colorID] else { continue }
                var X = (Double(p.x) + Double(p.w) / 2) * 20, Z = (Double(p.z) + Double(p.d) / 2) * 20
                var Y = -Double(p.top) * 8
                var m = p.rotated ? "0 0 1 0 1 0 -1 0 0" : "1 0 0 0 1 0 0 0 1"
                if p.rot >= 0, let sh = db.shapeByRef[p.ref] {
                    // l'origine de la pièce LDraw se déduit du centre de son empreinte et du plan de son dessus
                    let R = ShapeDef.matrix(p.rot)
                    let lx = -sh.cx, ly = -sh.ytop, lz = -sh.cz
                    X += R[0] * lx + R[1] * ly + R[2] * lz
                    Z += R[6] * lx + R[7] * ly + R[8] * lz
                    Y += R[3] * lx + R[4] * ly + R[5] * lz
                    m = R.map { fmt($0) }.joined(separator: " ")
                }
                s += "1 \(c.ldrawColorToken) \(fmt(X)) \(fmt(Y)) \(fmt(Z)) \(m) \(p.ref).dat\n"
            }
            s += "0 STEP\n"
        }
        return s
    }
    static func fmt(_ v: Double) -> String { v == v.rounded() ? String(Int(v)) : String(v) }

    public static func csv(parts: [PartLine]) -> String {
        func q(_ s: String) -> String { "\"" + s.replacingOccurrences(of: "\"", with: "\"\"") + "\"" }
        var s = "part_num,name,color_id,color_name,ldraw_color,element_id,quantity\n"
        for p in parts { s += "\(p.ref),\(q(p.name)),\(p.colorID),\(q(p.colorName)),\(p.ldrawToken),\(p.elementID),\(p.quantity)\n" }
        return s
    }
}
