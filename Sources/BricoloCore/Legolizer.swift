import Foundation

public enum PaletteMode: String, CaseIterable, Sendable { case reduced, complete, mono }
public enum PieceCap: String, CaseIterable, Sendable { case small, normal, large }

public struct LegoSettings: Sendable {
    public var palette: PaletteMode = .reduced
    public var colorSmoothing = 2        // 0…3 passes de lissage (niveau de détail des couleurs)
    public var paletteSize = 8           // nombre de couleurs de la palette adaptée
    public var hollow = 0                // 0 = plein, 1 ou 2 = épaisseur de coque en tenons
    public var pieceCap: PieceCap = .normal
    public var maxStepPieces = 24
    public var grounded = false          // vrai : tout doit toucher la plaque de base ; faux : modèle libre (à tenir en main), seule la cohésion compte
    public var shapes = true             // pièces de forme (pentes, courbes, cônes…) là où elles collent mieux à la surface
    public var maxBridge = 9             // hauteur max (plaques) d'un pilier de liaison
    public init() {}
}

/// Une pièce posée. Origine (x, z, level) = coin minimal ; w selon X, d selon Z, h en plaques.
public struct PlacedPiece: Sendable, Identifiable {
    public var id: Int
    public var ref: String
    public var colorID: Int
    public var x: Int, z: Int, level: Int
    public var w: Int, d: Int, h: Int
    public var rotated: Bool
    /// Pièce de forme (pente, courbe…) : rotation 0…3 quarts de tour autour de la verticale (matrice LDraw) ; -1 pour une pièce droite.
    public var rot: Int = -1
    public var top: Int { level + h }
    public init(id: Int, ref: String, colorID: Int, x: Int, z: Int, level: Int, w: Int, d: Int, h: Int, rotated: Bool, rot: Int = -1) {
        self.id = id; self.ref = ref; self.colorID = colorID; self.x = x; self.z = z; self.level = level; self.w = w; self.d = d; self.h = h; self.rotated = rotated; self.rot = rot
    }
}

public struct SolidityReport: Sendable {
    public var pieceCount = 0
    public var islandsRemoved = 0
    public var bridgesAdded = 0
    public var weakPieces = 0
    public var seamTotal = 0
    public var seamAligned = 0
    public var score: Int { pieceCount == 0 ? 0 : max(0, 100 - Int(100.0 * Double(weakPieces) / Double(pieceCount))) }
    public var jointStagger: Int { seamTotal == 0 ? 100 : 100 - Int(100.0 * Double(seamAligned) / Double(seamTotal)) }
    public init() {}
}

public struct LegoModel: Sendable {
    public var nx: Int, nz: Int, nl: Int
    public var pieces: [PlacedPiece]
    public var report: SolidityReport
    public var palette: [ColorDef]
    public var grounded = false
    public init(nx: Int, nz: Int, nl: Int, pieces: [PlacedPiece], report: SolidityReport, palette: [ColorDef], grounded: Bool = false) {
        self.nx = nx; self.nz = nz; self.nl = nl; self.pieces = pieces; self.report = report; self.palette = palette; self.grounded = grounded
    }
}

public enum Legolizer {
    // MARK: palette
    static let reducedIDs = [0, 15, 71, 72, 7, 4, 14, 1, 2, 10, 326, 25, 19, 78, 84, 70, 308, 272, 288, 320, 28, 85, 27, 191, 8]
    static let excluded = ["pearl", "metal", "glitter", "chrome", "opal", "satin", "speckle", "milky", "glow", "flat silver", "flat dark gold", "glow"]

    /// Distance entre une couleur de l'objet et une brique : clarté/saturation (teinte d'abord) PLUS l'écart de teinte en degrés quand les deux
    /// sont franches. Sans lui, un violet peu saturé tombait sur le bleu voisin ; un bleu à 33° de la teinte ne bat plus une lavande à 8°.
    static func colorDist(_ cell: Lab, _ cand: Lab) -> Double {
        var d = cell.perceptual(cand)
        let c1 = (cell.a * cell.a + cell.b * cell.b).squareRoot(), c2 = (cand.a * cand.a + cand.b * cand.b).squareRoot()
        if c1 > 10 && c2 > 10 {
            var dh = abs(atan2(cell.b, cell.a) - atan2(cand.b, cand.a)) * 180 / .pi
            if dh > 180 { dh = 360 - dh }
            d += dh * dh / 10 * min(1, min(c1, c2) / 20)
        }
        return d
    }

    public static func palette(_ mode: PaletteMode, db: PartsDatabase, meanRGB: RGB8, model: VoxelModel? = nil, size: Int = 16) -> [ColorDef] {
        let ok = db.buildableColors.filter { c in !excluded.contains { c.name.lowercased().contains($0) } }
        switch mode {
        case .reduced:
            // Palette adaptée : les `size` couleurs Lego les plus utiles pour CETTE image.
            if let model {
                var hist = [Int: Int]()
                for i in 0..<model.filled.count where model.filled[i] { hist[model.rgb[i].packed, default: 0] += 1 }
                if ProcessInfo.processInfo.environment["BRICOLO_DEBUG"] != nil { for (k, n) in hist.sorted(by: { $0.value > $1.value }).prefix(6) { FileHandle.standardError.write(Data("hist \(String(k, radix: 16)) \(n)\n".utf8)) } }
                let labs = ok.map { $0.lab }
                if ProcessInfo.processInfo.environment["BRICOLO_PALTEST"] != nil {
                    for (k, n) in hist.sorted(by: { $0.value > $1.value }).prefix(6) {
                        let lab = RGB8(r: UInt8(k >> 16), g: UInt8((k >> 8) & 255), b: UInt8(k & 255)).lab
                        let near = ok.sorted { $0.lab.perceptual(lab) < $1.lab.perceptual(lab) }.prefix(3).map { "\($0.name) \(String(format: "%.0f", $0.lab.perceptual(lab).squareRoot()))" }
                        FileHandle.standardError.write(Data("PALTEST \(String(k, radix: 16)) n=\(n) → \(near.joined(separator: ", "))\n".utf8))
                        if ProcessInfo.processInfo.environment["BRICOLO_PALTEST"] == "2" { for c in ok where (c.lab.a > 25 && c.lab.l > 30 && c.lab.l < 70) { FileHandle.standardError.write(Data("  DB \(c.name) L\(Int(c.lab.l)) a\(Int(c.lab.a)) b\(Int(c.lab.b)) pop \(c.popularity)\n".utf8)) } }
                    }
                }
                // Une famille de couleur = une brique. Le regroupement en familles a déjà décidé des couleurs de l'objet ; chaque
                // famille prend la brique Lego la plus proche (teinte d'abord). Plus d'élagage par fréquence, qui faisait disparaître un
                // violet franc au profit du bleu voisin.
                if ProcessInfo.processInfo.environment["BRICOLO_PALOLD"] == nil {
                    let total = max(1, hist.values.reduce(0, +))
                    var byLego = [Int: Int]()
                    for (key, n) in hist where n * 1000 >= total * 2 {
                        let lab = RGB8(r: UInt8(key >> 16), g: UInt8((key >> 8) & 255), b: UInt8(key & 255)).lab
                        var best = 0, bd = Double.infinity
                        for (j, l) in labs.enumerated() { let d = colorDist(lab, l); if d < bd { bd = d; best = j } }
                        byLego[best, default: 0] += n
                    }
                    let kept = byLego.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }.prefix(size).map { ok[$0.key] }
                    if !kept.isEmpty { return kept }
                }
                var counts = [Int](repeating: 0, count: ok.count)
                for (key, n) in hist {
                    let lab = RGB8(r: UInt8(key >> 16), g: UInt8((key >> 8) & 255), b: UInt8(key & 255)).lab
                    var best = 0, bd = Double.infinity
                    for (j, l) in labs.enumerated() { let d = colorDist(lab, l); if d < bd { bd = d; best = j } }
                    counts[best] += n
                }
                let total = max(1, counts.reduce(0, +))
                // Une teinte saturée même rare (fenêtre bleue, aileron jaune) mérite sa place : sinon elle devient un pastel voisin.
                func chroma(_ c: ColorDef) -> Double { (c.lab.a * c.lab.a + c.lab.b * c.lab.b).squareRoot() }
                // Un gris ou un beige terne de ton moyen n'est souvent que l'ombre d'une autre teinte : il doit peser beaucoup pour être gardé.
                func weight(_ c: ColorDef, _ n: Int) -> Double { Double(n) * (chroma(c) > 35 ? 5 : (chroma(c) < 20 && c.lab.l > 35 && c.lab.l < 72 ? 0.04 : 1)) }
                let picked = zip(ok, counts).filter { $0.1 > 0 && (weight($0.0, $0.1) * 400 >= Double(total)) }
                    .sorted { weight($0.0, $0.1) > weight($1.0, $1.1) }.prefix(size).map { $0.0 }
                // Deux couleurs trop proches (ombre d'une même teinte) ne font qu'abîmer l'aplat : on ne garde que la plus fréquente.
                let minD = Double(ProcessInfo.processInfo.environment["BRICOLO_PALD"] ?? "") ?? 22
                var kept = [ColorDef]()
                for c in picked where !kept.contains(where: { $0.lab.perceptual(c.lab) < minD && (chroma($0) > 35) == (chroma(c) > 35) }) { kept.append(c) }
                if !kept.isEmpty { return kept }
            }
            let r = reducedIDs.compactMap { id in ok.first { $0.id == id } }
            return r.isEmpty ? Array(ok.prefix(12)) : r
        case .complete:
            return ok.filter { $0.popularity >= 2500 }
        case .mono:
            let lab = meanRGB.lab
            return [ok.min { $0.lab.distance2(lab) < $1.lab.distance2(lab) }!]
        }
    }

    // MARK: pipeline
    public static func run(model: VoxelModel, db: PartsDatabase, settings: LegoSettings,
                           progress: (@Sendable (Double, String) -> Void)? = nil) -> LegoModel {
        let nx = model.nx, nz = model.nz, nl = model.nl
        progress?(0.05, L.t("Couleurs Lego", "Lego colours"))
        var sr = 0, sg = 0, sb = 0, n = 0
        for i in 0..<model.filled.count where model.filled[i] { sr += Int(model.rgb[i].r); sg += Int(model.rgb[i].g); sb += Int(model.rgb[i].b); n += 1 }
        let mean = n > 0 ? RGB8(r: UInt8(sr / n), g: UInt8(sg / n), b: UInt8(sb / n)) : RGB8(r: 128, g: 128, b: 128)
        let pal = palette(settings.palette, db: db, meanRGB: mean, model: model, size: settings.paletteSize)
        let labs = pal.map { $0.lab }
        if ProcessInfo.processInfo.environment["BRICOLO_DEBUG"] != nil { for (i, c) in pal.enumerated() { FileHandle.standardError.write(Data("pal \(i) \(c.name) L\(Int(c.lab.l)) a\(Int(c.lab.a)) b\(Int(c.lab.b))\n".utf8)) } }
        var cache = [Int: Int16]()
        var grid = [Int16](repeating: -1, count: model.filled.count)
        for i in 0..<model.filled.count where model.filled[i] {
            let c = model.rgb[i], key = c.packed
            if let v = cache[key] { grid[i] = v; continue }
            let lab = c.lab
            var best = 0, bd = Double.infinity
            for (j, l) in labs.enumerated() { let d = colorDist(lab, l); if d < bd { bd = d; best = j } }
            cache[key] = Int16(best); grid[i] = Int16(best)
        }
        // lissage majoritaire 3D
        if settings.colorSmoothing > 0 && pal.count > 1 {
            for _ in 0..<settings.colorSmoothing {
                var out = grid
                var votes = [Int](repeating: 0, count: pal.count)
                for l in 0..<nl { for z in 0..<nz { for x in 0..<nx {
                    let i = (l * nz + z) * nx + x
                    guard grid[i] >= 0 else { continue }
                    for k in 0..<pal.count { votes[k] = 0 }
                    votes[Int(grid[i])] += 2
                    for (dx, dz, dl) in [(1, 0, 0), (-1, 0, 0), (0, 1, 0), (0, -1, 0), (0, 0, 1), (0, 0, -1)] {
                        let xx = x + dx, zz = z + dz, ll = l + dl
                        if xx >= 0, zz >= 0, ll >= 0, xx < nx, zz < nz, ll < nl {
                            let g = grid[(ll * nz + zz) * nx + xx]
                            if g >= 0 { votes[Int(g)] += 1 }
                        }
                    }
                    var b = Int(grid[i])
                    for k in 0..<pal.count where votes[k] > votes[b] { b = k }
                    out[i] = Int16(b)
                } } }
                grid = out
            }
        }
        // Taches isolées : un amas de quelques cases (≤ 7) d'une couleur, presque entièrement entouré d'une autre, est du bruit
        // (trait de contour du dessin, reflet) : il prend la couleur dominante de ses voisines. Les yeux et motifs plus grands restent.
        if pal.count > 1 {
            for _ in 0..<2 {
                var seenC = [Bool](repeating: false, count: grid.count)
                let dirs = [(1, 0, 0), (-1, 0, 0), (0, 1, 0), (0, -1, 0), (0, 0, 1), (0, 0, -1)]
                for start in 0..<grid.count where grid[start] >= 0 && !seenC[start] {
                    let color = grid[start]
                    var comp = [start]; seenC[start] = true
                    var head = 0
                    var tooBig = false
                    while head < comp.count {
                        let i = comp[head]; head += 1
                        let x = i % nx, z = (i / nx) % nz, l = i / (nx * nz)
                        for (dx, dz, dl) in dirs {
                            let X = x + dx, Z = z + dz, L = l + dl
                            guard X >= 0, Z >= 0, L >= 0, X < nx, Z < nz, L < nl else { continue }
                            let j = (L * nz + Z) * nx + X
                            if grid[j] == color && !seenC[j] { seenC[j] = true; comp.append(j); if comp.count > 80 { tooBig = true } }
                        }
                        if tooBig { break }
                    }
                    if tooBig {
                        // finir de marquer la grande composante pour ne pas la reparcourir
                        while head < comp.count {
                            let i = comp[head]; head += 1
                            let x = i % nx, z = (i / nx) % nz, l = i / (nx * nz)
                            for (dx, dz, dl) in dirs {
                                let X = x + dx, Z = z + dz, L = l + dl
                                guard X >= 0, Z >= 0, L >= 0, X < nx, Z < nz, L < nl else { continue }
                                let j = (L * nz + Z) * nx + X
                                if grid[j] == color && !seenC[j] { seenC[j] = true; comp.append(j) }
                            }
                        }
                        continue
                    }
                    let inComp = Set(comp)
                    var votes = [Int16: Int](), total = 0
                    for i in comp {
                        let x = i % nx, z = (i / nx) % nz, l = i / (nx * nz)
                        for (dx, dz, dl) in dirs {
                            let X = x + dx, Z = z + dz, L = l + dl
                            guard X >= 0, Z >= 0, L >= 0, X < nx, Z < nz, L < nl else { continue }
                            let j = (L * nz + Z) * nx + X
                            if inComp.contains(j) || grid[j] < 0 { continue }
                            votes[grid[j], default: 0] += 1; total += 1
                        }
                    }
                    let lim = Double(ProcessInfo.processInfo.environment["BRICOLO_PATCHD"] ?? "") ?? 30
                    if total >= 5, let (best, v) = votes.max(by: { $0.value < $1.value }), best != color, Double(v) / Double(total) >= (comp.count <= 7 ? 0.5 : 0.6),
                       comp.count <= 7 || labs[Int(color)].perceptual(labs[Int(best)]) < lim {
                        for i in comp { grid[i] = best }
                    }
                }
            }
        }
        // intérieur creux : on garde une coque
        if settings.hollow > 0 {
            progress?(0.2, L.t("Intérieur creux", "Hollowing"))
            var filled = grid.map { $0 >= 0 }
            let t = settings.hollow
            func erode(_ src: [Bool], axis: Int, r: Int) -> [Bool] {
                var o = src
                for l in 0..<nl { for z in 0..<nz { for x in 0..<nx {
                    var all = true
                    for k in -r...r {
                        let xx = axis == 0 ? x + k : x, zz = axis == 1 ? z + k : z, ll = axis == 2 ? l + k : l
                        if xx < 0 || zz < 0 || ll < 0 || xx >= nx || zz >= nz || ll >= nl || !src[(ll * nz + zz) * nx + xx] { all = false; break }
                    }
                    o[(l * nz + z) * nx + x] = all
                } } }
                return o
            }
            filled = erode(erode(erode(filled, axis: 0, r: t), axis: 1, r: t), axis: 2, r: 3 * t)
            for i in 0..<grid.count where filled[i] { grid[i] = -1 }
        }

        let tiler = Tiler(nx: nx, nz: nz, nl: nl, palette: pal, db: db, cap: settings.pieceCap)
        var shapePieces = [PlacedPiece](), claimed = [Bool](repeating: false, count: grid.count)
        if settings.shapes {
            progress?(0.25, L.t("Pièces de forme (pentes, courbes)", "Shaped pieces (slopes, curves)"))
            var target = model.tmask.count == grid.count ? model.tmask : [UInt32](repeating: 0, count: grid.count)
            for i in 0..<grid.count { if grid[i] < 0 { target[i] = 0 } else if target[i] == 0 { target[i] = 0xFFFF_FFFF } }
            (shapePieces, claimed) = tiler.planShapes(grid: grid, target: target)
        }
        var report = SolidityReport()
        var pieces = [PlacedPiece]()
        for iteration in 0..<8 {
            progress?(0.3 + 0.08 * Double(iteration), L.t("Placement des pièces", "Placing pieces"))
            pieces = tiler.tileAll(grid: grid, variant: iteration % 2, claimed: claimed, shapePieces: shapePieces)
            let islands = Solidity.islands(pieces: pieces, nx: nx, nz: nz, nl: nl, grounded: settings.grounded)
            if islands.isEmpty { break }
            progress?(0.35 + 0.08 * Double(iteration), L.t("Vérification de solidité", "Checking solidity"))
            let (b, r) = Solidity.repair(grid: &grid, islands: islands, pieces: pieces, nx: nx, nz: nz, nl: nl, maxBridge: settings.maxBridge, grounded: settings.grounded)
            report.bridgesAdded += b; report.islandsRemoved += r
            // une pièce de forme dont toute l'emprise a été vidée par la réparation (île retirée) ne doit pas revenir
            if r > 0 {
                shapePieces = shapePieces.filter { p in
                    for l in p.level..<min(nl, p.top) { for z in p.z..<(p.z + p.d) { for x in p.x..<(p.x + p.w) where grid[(l * nz + z) * nx + x] >= 0 { return true } } }
                    return false
                }
            }
            if iteration == 7 { pieces = tiler.tileAll(grid: grid, variant: 0, claimed: claimed, shapePieces: shapePieces) }
        }
        // dernier garde-fou : toute pièce encore non reliée au sol est retirée
        let leftovers = Solidity.islands(pieces: pieces, nx: nx, nz: nz, nl: nl, grounded: settings.grounded)
        if !leftovers.isEmpty {
            let drop = Set(leftovers.flatMap { $0 })
            report.islandsRemoved += leftovers.count
            pieces = pieces.filter { !drop.contains($0.id) }
        }
        for i in pieces.indices { pieces[i].id = i }
        Solidity.measure(&report, pieces: pieces, nx: nx, nz: nz, nl: nl)
        progress?(1, L.t("Terminé", "Done"))
        if ProcessInfo.processInfo.environment["BRICOLO_DEBUG"] != nil {
            FileHandle.standardError.write(Data("pièces \(pieces.count), pièces de forme \(pieces.filter { $0.rot >= 0 }.count)\n".utf8))
        }
        if ProcessInfo.processInfo.environment["BRICOLO_DEBUG"] != nil {
            // Contrôle qualité chiffré, calculé sur le grille finale (cases occupées par les pièces posées).
            var occ = [Int16](repeating: -1, count: nx * nz * nl)
            for p in pieces { for l in p.level..<min(nl, p.top) { for z in p.z..<(p.z + p.d) { for x in p.x..<(p.x + p.w) { occ[(l * nz + z) * nx + x] = Int16(p.colorID) } } } }
            // 1. taches : composantes de même couleur (6 voisins) de moins de 6 cases
            var seenC = [Bool](repeating: false, count: occ.count), specks = 0, patches = 0
            let dirs = [(1, 0, 0), (-1, 0, 0), (0, 1, 0), (0, -1, 0), (0, 0, 1), (0, 0, -1)]
            for s0 in 0..<occ.count where occ[s0] >= 0 && !seenC[s0] {
                var stack = [s0], n = 0; seenC[s0] = true
                while let i = stack.popLast() {
                    n += 1
                    let x = i % nx, z = (i / nx) % nz, l = i / (nx * nz)
                    for (dx, dz, dl) in dirs {
                        let X = x + dx, Z = z + dz, L = l + dl
                        guard X >= 0, Z >= 0, L >= 0, X < nx, Z < nz, L < nl else { continue }
                        let j = (L * nz + Z) * nx + X
                        if occ[j] == occ[s0] && !seenC[j] { seenC[j] = true; stack.append(j) }
                    }
                }
                if n < 6 { specks += 1 } else if n < 40 { patches += 1 }
            }
            // 2. cavités : cases vides non joignables depuis l'extérieur
            var out0 = [Bool](repeating: false, count: occ.count), q = [Int]()
            for l in 0..<nl { for z in 0..<nz { for x in 0..<nx where l == 0 || z == 0 || x == 0 || z == nz - 1 || x == nx - 1 || l == nl - 1 {
                let i = (l * nz + z) * nx + x; if occ[i] < 0 && !out0[i] { out0[i] = true; q.append(i) } } } }
            while let i = q.popLast() {
                let x = i % nx, z = (i / nx) % nz, l = i / (nx * nz)
                for (dx, dz, dl) in dirs {
                    let X = x + dx, Z = z + dz, L = l + dl
                    guard X >= 0, Z >= 0, L >= 0, X < nx, Z < nz, L < nl else { continue }
                    let j = (L * nz + Z) * nx + X
                    if occ[j] < 0 && !out0[j] { out0[j] = true; q.append(j) }
                }
            }
            var cav = 0, solid = 0
            for i in 0..<occ.count { if occ[i] >= 0 { solid += 1 } else if !out0[i] { cav += 1 } }
            FileHandle.standardError.write(Data("QUALITE taches(<6) \(specks) patchs(<40) \(patches) cavites \(cav) cases \(solid) pieces \(pieces.count) couleurs \(Set(pieces.map { $0.colorID }).count)\n".utf8))
        }
        var out = LegoModel(nx: nx, nz: nz, nl: nl, pieces: pieces, report: report, palette: pal)
        out.grounded = settings.grounded
        return out
    }
}

/// Une pièce de forme sous une des 4 rotations (quarts de tour de la matrice LDraw), masques déjà tournés.
struct ShapeVariant {
    let shape: Int, rot: Int
    let w: Int, d: Int, h: Int
    let cells: [(Int, Int, Int, UInt32)]      // (dx, dz, couche depuis le haut, masque) des cases non vides
    let sig: Int                              // case partielle servant d'ancre à la recherche

    /// Rotation d'un masque 4 × 4 × 2 : r = 1 (x' = z, z' = -x), 2, 3 comme la matrice LDraw correspondante.
    static func rotate(_ m: UInt32, _ r: Int) -> UInt32 {
        guard r > 0, m != 0, m != 0xFFFF_FFFF else { return m }
        var o: UInt32 = 0
        for sy in 0..<2 { for sz in 0..<4 { for sx in 0..<4 where m >> UInt32((sy * 4 + sz) * 4 + sx) & 1 == 1 {
            let (nx, nz): (Int, Int) = r == 1 ? (sz, 3 - sx) : r == 2 ? (3 - sx, 3 - sz) : (3 - sz, sx)
            o |= 1 << UInt32((sy * 4 + nz) * 4 + nx)
        } } }
        return o
    }

    static func all(_ shapes: [ShapeDef]) -> [ShapeVariant] {
        var out = [ShapeVariant]()
        for (si, sh) in shapes.enumerated() {
            var seen = Set<[UInt32]>()
            for r in 0..<4 {
                let w = r % 2 == 0 ? sh.w : sh.d, d = r % 2 == 0 ? sh.d : sh.w
                var masks = [UInt32](repeating: 0, count: w * d * sh.h)
                for l in 0..<sh.h { for j in 0..<sh.d { for i in 0..<sh.w {
                    let m = ShapeDef.rotateMaskIfNeeded(sh.occ[(l * sh.d + j) * sh.w + i], r)
                    let (ni, nj): (Int, Int) = r == 0 ? (i, j) : r == 1 ? (j, sh.w - 1 - i) : r == 2 ? (sh.w - 1 - i, sh.d - 1 - j) : (sh.d - 1 - j, i)
                    masks[(l * d + nj) * w + ni] = m
                } } }
                if !seen.insert(masks).inserted { continue }                // pièce symétrique : rotation inutile
                var cells = [(Int, Int, Int, UInt32)]()
                for l in 0..<sh.h { for j in 0..<d { for i in 0..<w where masks[(l * d + j) * w + i] != 0 { cells.append((i, j, l, masks[(l * d + j) * w + i])) } } }
                guard let sig = cells.firstIndex(where: { $0.3 != 0xFFFF_FFFF }) else { continue }
                out.append(ShapeVariant(shape: si, rot: r, w: w, d: d, h: sh.h, cells: cells, sig: sig))
            }
        }
        return out
    }
}

extension ShapeDef {
    static func rotateMaskIfNeeded(_ m: UInt32, _ r: Int) -> UInt32 { ShapeVariant.rotate(m, r) }
}

// MARK: - Placement glouton couche par couche

struct Tiler {
    let nx: Int, nz: Int, nl: Int
    let palette: [ColorDef]
    let tables: [PieceKind: [[Int: PieceChoice]]]   // par indice de palette
    let maxRun = 16
    let db: PartsDatabase
    let variants: [ShapeVariant]

    init(nx: Int, nz: Int, nl: Int, palette: [ColorDef], db: PartsDatabase, cap: PieceCap) {
        self.nx = nx; self.nz = nz; self.nl = nl; self.palette = palette; self.db = db
        self.variants = ShapeVariant.all(db.shapes)
        func allowed(_ key: Int) -> Bool {
            let a = key / 64, b = key % 64
            switch cap { case .small: return a <= 2 && b <= 8; case .normal: return a <= 4 && b <= 12; case .large: return true }
        }
        var t: [PieceKind: [[Int: PieceChoice]]] = [:]
        for kind in [PieceKind.brick, .plate] {
            t[kind] = palette.map { c in db.table(kind: kind, color: c.id).filter { allowed($0.key) } }
        }
        tables = t
    }

    func tileAll(grid: [Int16], variant: Int, claimed: [Bool], shapePieces: [PlacedPiece]) -> [PlacedPiece] {
        var out = [PlacedPiece]()
        var top = [Int32](repeating: -1, count: nx * nz)
        var uid: Int32 = 0
        func layer(_ m: [Int16], _ kind: PieceKind, _ level: Int, _ h: Int, _ parity: Int) {
            let r = tileLayer(m, kind: kind, level: level, h: h, parity: parity, below: top)
            for p in r { uid += 1; for z in p.z..<(p.z + p.d) { for x in p.x..<(p.x + p.w) { top[z * nx + x] = uid } } }
            out += r
        }
        let blocks = (nl + 2) / 3
        for b in 0..<blocks {
            let l0 = b * 3, levels = min(3, nl - l0)
            var brickMask = [Int16](repeating: -1, count: nx * nz)
            func free(_ l: Int, _ c: Int) -> Bool { !claimed[l * nx * nz + c] }
            if levels == 3 {
                for c in 0..<(nx * nz) where free(l0, c) && free(l0 + 1, c) && free(l0 + 2, c) {
                    let a = grid[l0 * nx * nz + c]
                    if a >= 0, grid[(l0 + 1) * nx * nz + c] == a, grid[(l0 + 2) * nx * nz + c] == a { brickMask[c] = a }
                }
                layer(brickMask, .brick, l0, 3, (b + variant) & 1)
            }
            for k in 0..<levels {
                var m = [Int16](repeating: -1, count: nx * nz)
                for c in 0..<(nx * nz) where brickMask[c] < 0 && free(l0 + k, c) { m[c] = grid[(l0 + k) * nx * nz + c] }
                layer(m, .plate, l0 + k, 1, (l0 + k + variant) & 1)
            }
        }
        out += shapePieces
        for i in out.indices { out[i].id = i }
        return out
    }

    /// Pose les pièces de forme (pentes, courbes, cônes, cales…) : pour chaque pièce du catalogue, sous ses 4 rotations, on
    /// compare sa forme sous-case par sous-case à la forme à reproduire. Elle est retenue quand elle colle mieux à la surface
    /// que des briques droites (le gain est la différence d'erreur entre les deux, en sous-cases) et qu'une seule couleur domine.
    /// Les meilleurs gains d'abord ; deux pièces ne se recouvrent jamais.
    func planShapes(grid: [Int16], target: [UInt32]) -> ([PlacedPiece], [Bool]) {
        let nxz = nx * nz
        var claimed = [Bool](repeating: false, count: grid.count)
        let full: UInt32 = 0xFFFF_FFFF
        // cases de surface : pleines côté matière, mais pas entièrement
        var surface = [Int]()
        for i in 0..<grid.count where grid[i] >= 0 && target[i] != full { surface.append(i) }
        guard !surface.isEmpty, !variants.isEmpty else { return ([], claimed) }
        struct Cand { var gain: Int; var cells: Int; var v: Int32; var x: Int32; var z: Int32; var level: Int32; var color: Int16 }
        var cands = [Cand]()
        let minGain = Int(ProcessInfo.processInfo.environment["BRICOLO_GAIN"] ?? "") ?? 5
        let rel = Int(ProcessInfo.processInfo.environment["BRICOLO_REL"] ?? "") ?? 25
        let shapeMax = Int(ProcessInfo.processInfo.environment["BRICOLO_SHAPEMAX"] ?? "") ?? 3
        var weight = [Int](repeating: 0, count: palette.count)
        let colorSets: [Set<Int>] = db.shapes.map { db.colorsOfPiece[$0.ref] ?? [] }
        for (vi, v) in variants.enumerated() {
            if max(v.w, v.d) > shapeMax || v.h > 3 { continue }   // une pièce de forme longue sur un gain faible fait une tige parasite
            let (sdx, sdz, sl, smask) = v.cells[v.sig]
            for i in surface {
                if (smask ^ target[i]).nonzeroBitCount > 10 { continue }
                let xs = i % nx, zs = (i / nx) % nz, ls = i / nxz
                let ax = xs - sdx, az = zs - sdz, alevel = ls - v.h + 1 + sl          // sl : couche de la case-signature depuis le haut
                if ax < 0 || az < 0 || alevel < 0 || ax + v.w > nx || az + v.d > nz || alevel + v.h > nl { continue }
                var gain = 0, ok = true
                for k in 0..<palette.count { weight[k] = 0 }
                var total = 0
                for (dx, dz, l, mask) in v.cells {
                    let c = ((alevel + v.h - 1 - l) * nz + (az + dz)) * nx + ax + dx
                    let g = grid[c]
                    if g < 0 || claimed[c] { ok = false; break }
                    let t = target[c]
                    let ep = (mask ^ t).nonzeroBitCount
                    if ep > 18 { ok = false; break }
                    gain += (full ^ t).nonzeroBitCount - ep
                    let w = mask.nonzeroBitCount
                    if w >= 8 { weight[Int(g)] += w; total += w }
                }
                if !ok || gain < minGain || gain * 100 < rel * 32 * v.cells.count || total == 0 { continue }
                var best = 0
                for k in 1..<palette.count where weight[k] > weight[best] { best = k }
                if weight[best] * 100 < total * 75 || !colorSets[v.shape].contains(palette[best].id) { continue }
                cands.append(Cand(gain: gain, cells: v.cells.count, v: Int32(vi), x: Int32(ax), z: Int32(az), level: Int32(alevel), color: Int16(best)))
            }
        }
        cands.sort { ($0.gain, $0.cells) > ($1.gain, $1.cells) }
        var out = [PlacedPiece]()
        for cd in cands {
            let v = variants[Int(cd.v)]
            let ax = Int(cd.x), az = Int(cd.z), alevel = Int(cd.level)
            var free = true
            for (dx, dz, l, _) in v.cells where claimed[((alevel + v.h - 1 - l) * nz + az + dz) * nx + ax + dx] { free = false; break }
            if !free { continue }
            for (dx, dz, l, _) in v.cells { claimed[((alevel + v.h - 1 - l) * nz + az + dz) * nx + ax + dx] = true }
            out.append(PlacedPiece(id: 0, ref: db.shapes[v.shape].ref, colorID: palette[Int(cd.color)].id, x: ax, z: az, level: alevel,
                                   w: v.w, d: v.d, h: v.h, rotated: false, rot: v.rot))
        }
        if ProcessInfo.processInfo.environment["BRICOLO_DEBUG"] != nil {
            var covered = 0, errAfter = 0, errBefore = 0
            for i in surface { errBefore += (full ^ target[i]).nonzeroBitCount; if !claimed[i] { errAfter += (full ^ target[i]).nonzeroBitCount } }
            for i in 0..<claimed.count where claimed[i] { covered += 1 }
            FileHandle.standardError.write(Data("FORMES \(out.count) pièces de forme, \(covered) cases, surface à habiller \(surface.count) cases\n".utf8))
            _ = (errAfter, errBefore)
        }
        return (out, claimed)
    }

    /// Les couches impaires sont pavées en miroir (ancrage à l'autre bord) pour décaler les joints.
    func tileLayer(_ maskIn: [Int16], kind: PieceKind, level: Int, h: Int, parity: Int, below: [Int32]) -> [PlacedPiece] {
        guard parity == 1 else { return tileLayerRaw(maskIn, kind: kind, level: level, h: h, parity: 0, below: below) }
        var flipped = maskIn, fb = below
        for z in 0..<nz { for x in 0..<nx { flipped[z * nx + x] = maskIn[z * nx + (nx - 1 - x)]; fb[z * nx + x] = below[z * nx + (nx - 1 - x)] } }
        var out = tileLayerRaw(flipped, kind: kind, level: level, h: h, parity: 1, below: fb)
        for i in out.indices { out[i].x = nx - (out[i].x + out[i].w) }
        return out
    }

    func tileLayerRaw(_ mask: [Int16], kind: PieceKind, level: Int, h: Int, parity: Int, below: [Int32]) -> [PlacedPiece] {
        var done = [Bool](repeating: false, count: nx * nz)
        var out = [PlacedPiece]()
        func runZ(_ x: Int, _ z: Int, _ c: Int16) -> Int {
            var r = 0
            while r < maxRun, z + r < nz, !done[(z + r) * nx + x], mask[(z + r) * nx + x] == c { r += 1 }
            return r
        }
        func seamAt(_ a: Int, _ b: Int) -> Bool { below[a] >= 0 && below[b] >= 0 && below[a] != below[b] }
        func aligned(_ x: Int, _ z: Int, _ w: Int, _ d: Int) -> Int {
            var n = 0
            for k in 0..<d { if x + w < nx, seamAt(( z + k) * nx + x + w - 1, (z + k) * nx + x + w) { n += 1 }
                             if x > 0, seamAt((z + k) * nx + x - 1, (z + k) * nx + x) { n += 1 } }
            for k in 0..<w { if z + d < nz, seamAt((z + d - 1) * nx + x + k, (z + d) * nx + x + k) { n += 1 }
                             if z > 0, seamAt((z - 1) * nx + x + k, z * nx + x + k) { n += 1 } }
            return n
        }
        func place(_ x: Int, _ z: Int) {
            let i = z * nx + x
            guard !done[i], mask[i] >= 0 else { return }
            let c = mask[i]
            let table = tables[kind]![Int(c)]
            var best: (area: Int, w: Int, d: Int, choice: PieceChoice, score: Int)?
            var hmin = maxRun
            for w in 1...maxRun {
                let xx = x + w - 1
                guard xx < nx else { break }
                let r = runZ(xx, z, c)
                if r == 0 { break }
                hmin = min(hmin, r)
                for d in stride(from: hmin, through: 1, by: -1) {
                    guard let ch = table[PartsDatabase.sizeKey(w, d)] else { continue }
                    let area = w * d
                    let score = area * 3 - aligned(x, z, w, d)
                    var better = best == nil || score > best!.score
                    if !better, score == best!.score {
                        let mn = min(w, d), bmn = min(best!.w, best!.d)
                        if mn != bmn { better = mn > bmn }
                        else { better = parity == 0 ? (w > d && best!.w <= best!.d) : (d > w && best!.d <= best!.w) }
                    }
                    if better { best = (area, w, d, ch, score) }
                    break
                }
            }
            guard let b = best else { done[i] = true; return }
            for dz in 0..<b.d { for dx in 0..<b.w { done[(z + dz) * nx + x + dx] = true } }
            out.append(PlacedPiece(id: 0, ref: b.choice.ref, colorID: palette[Int(c)].id, x: x, z: z, level: level,
                                   w: b.w, d: b.d, h: h, rotated: b.w != b.choice.studsX || b.d != b.choice.studsZ))
        }
        if parity == 0 { for z in 0..<nz { for x in 0..<nx { place(x, z) } } }
        else { for x in 0..<nx { for z in 0..<nz { place(x, z) } } }
        return out
    }
}

// MARK: - Solidité

enum Solidity {
    static func owner(_ pieces: [PlacedPiece], nx: Int, nz: Int, nl: Int) -> [Int32] {
        var o = [Int32](repeating: -1, count: nx * nz * nl)
        for p in pieces { for l in p.level..<p.top { for z in p.z..<(p.z + p.d) { for x in p.x..<(p.x + p.w) { o[(l * nz + z) * nx + x] = Int32(p.id) } } } }
        return o
    }

    /// Composantes de pièces (contact par tenons, vers le haut ou le bas) non reliées au sol.
    static func islands(pieces: [PlacedPiece], nx: Int, nz: Int, nl: Int, grounded groundedMode: Bool = true) -> [[Int]] {
        let own = owner(pieces, nx: nx, nz: nz, nl: nl)
        var parent = Array(0..<pieces.count)
        func find(_ a: Int) -> Int { var a = a; while parent[a] != a { parent[a] = parent[parent[a]]; a = parent[a] }; return a }
        for p in pieces where p.level > 0 {
            for z in p.z..<(p.z + p.d) { for x in p.x..<(p.x + p.w) {
                let o = own[((p.level - 1) * nz + z) * nx + x]
                if o >= 0 { parent[find(p.id)] = find(Int(o)) }
            } }
        }
        var grounded = Set<Int>()
        if groundedMode {
            for p in pieces where p.level == 0 { grounded.insert(find(p.id)) }
        } else {
            // modèle libre : le plus gros ensemble de pièces reliées tient lieu de « sol »
            var size = [Int: Int]()
            for p in pieces { size[find(p.id), default: 0] += 1 }
            if let big = size.max(by: { $0.value < $1.value })?.key { grounded.insert(big) }
        }
        var groups: [Int: [Int]] = [:]
        for p in pieces where !grounded.contains(find(p.id)) { groups[find(p.id), default: []].append(p.id) }
        return Array(groups.values)
    }

    /// Relie les îlots au reste par un pilier court, sinon les supprime.
    static func repair(grid: inout [Int16], islands: [[Int]], pieces: [PlacedPiece], nx: Int, nz: Int, nl: Int, maxBridge: Int, grounded: Bool = true) -> (Int, Int) {
        var bridges = 0, removed = 0
        for isl in islands {
            // Un petit îlot trop loin du reste est supprimé ; un gros morceau (le corps d'un objet dont seuls les pieds touchent le sol)
            // est toujours relié, même par un long pilier : le perdre ruinerait tout le modèle.
            let maxBridge = isl.count >= 20 ? nl : (grounded ? maxBridge : min(maxBridge, 2))   // libre : une mèche ou un détail détaché est retiré plutôt que relié par un long pilier
            let ps = isl.map { pieces[$0] }
            let own = Set(isl)
            let ownerMap = owner(pieces, nx: nx, nz: nz, nl: nl)
            var best: (gap: Int, x: Int, z: Int, from: Int, to: Int, color: Int16)?
            var seen = Set<Int>()
            for p in ps { for z in p.z..<(p.z + p.d) { for x in p.x..<(p.x + p.w) {
                // bas de la colonne
                let col = z * nx + x
                if seen.contains(col) { continue }
                seen.insert(col)
                var lo = nl, hi = -1
                for q in ps where x >= q.x && x < q.x + q.w && z >= q.z && z < q.z + q.d { lo = min(lo, q.level); hi = max(hi, q.top - 1) }
                let colorIdx = grid[lo * nx * nz + col]
                // vers le bas
                var l = lo - 1
                while l >= 0, grid[l * nx * nz + col] < 0 { l -= 1 }
                if l < 0 { let gap = lo; if grounded, gap <= maxBridge, best == nil || gap < best!.gap { best = (gap, x, z, 0, lo - 1, colorIdx) } }
                else {
                    let o = Int(ownerMap[(l * nz + z) * nx + x])
                    if o >= 0, !own.contains(o), lo - 1 - l <= maxBridge, best == nil || lo - 1 - l < best!.gap { best = (lo - 1 - l, x, z, l + 1, lo - 1, colorIdx) }
                }
                // vers le haut
                var u = hi + 1
                while u < nl, grid[u * nx * nz + col] < 0 { u += 1 }
                if u < nl {
                    let o = Int(ownerMap[(u * nz + z) * nx + x])
                    if o >= 0, !own.contains(o), u - hi - 1 <= maxBridge, best == nil || u - hi - 1 < best!.gap { best = (u - hi - 1, x, z, hi + 1, u - 1, colorIdx) }
                }
            } } }
            // Pas de pilier sous l'îlot : on essaie une liaison par le côté. Une case voisine, dans la même couche que le bas de l'îlot,
            // posée sur une pièce du reste (éventuellement au bout d'une courte colonne) : l'îlot s'y accroche par ses tenons.
            if best == nil, ProcessInfo.processInfo.environment["BRICOLO_NOSIDE"] == nil {
                var seenSide = Set<Int>()
                for p in ps { for z in p.z..<(p.z + p.d) { for x in p.x..<(p.x + p.w) {
                    var lo = nl
                    for q in ps where x >= q.x && x < q.x + q.w && z >= q.z && z < q.z + q.d { lo = min(lo, q.level) }
                    guard lo < nl, lo > 0 else { continue }
                    let color = grid[lo * nx * nz + z * nx + x]
                    for (dx, dz) in [(1, 0), (-1, 0), (0, 1), (0, -1)] {
                        let X = x + dx, Z = z + dz
                        guard X >= 0, Z >= 0, X < nx, Z < nz, !seenSide.contains(Z * nx + X) else { continue }
                        // la case voisine à la couche `lo` doit être libre
                        guard grid[lo * nx * nz + Z * nx + X] < 0 else { continue }
                        seenSide.insert(Z * nx + X)
                        var l = lo - 1
                        while l >= 0, grid[l * nx * nz + Z * nx + X] < 0 { l -= 1 }
                        guard l >= 0 else { continue }
                        let o = Int(ownerMap[(l * nz + Z) * nx + X])
                        let gap = lo - 1 - l
                        if o >= 0, !own.contains(o), gap <= min(maxBridge, 3), best == nil || gap < best!.gap { best = (gap, X, Z, l + 1, lo, color) }
                    }
                } } }
            }
            if ProcessInfo.processInfo.environment["BRICOLO_DEBUG"] != nil { FileHandle.standardError.write(Data("île \(isl.count) pièces, pont \(best.map { String($0.gap) } ?? "aucun")\n".utf8)) }
            if let b = best, b.from <= b.to {
                for l in b.from...b.to { grid[l * nx * nz + b.z * nx + b.x] = b.color }
                bridges += 1
            } else {
                for p in ps { for l in p.level..<p.top { for z in p.z..<(p.z + p.d) { for x in p.x..<(p.x + p.w) { grid[(l * nz + z) * nx + x] = -1 } } } }
                removed += 1
            }
        }
        return (bridges, removed)
    }

    static func measure(_ r: inout SolidityReport, pieces: [PlacedPiece], nx: Int, nz: Int, nl: Int) {
        r.pieceCount = pieces.count
        let own = owner(pieces, nx: nx, nz: nz, nl: nl)
        var contacts = [Int](repeating: 0, count: pieces.count)
        for p in pieces where p.level > 0 {
            for z in p.z..<(p.z + p.d) { for x in p.x..<(p.x + p.w) {
                let o = own[((p.level - 1) * nz + z) * nx + x]
                if o >= 0 { contacts[p.id] += 1; contacts[Int(o)] += 1 }
            } }
        }
        r.weakPieces = pieces.filter { $0.w * $0.d >= 2 && contacts[$0.id] == 1 }.count
        // joints : coutures verticales qui se prolongent à l'identique d'une couche à l'autre
        func seam(_ l: Int, _ x: Int, _ z: Int, _ dx: Int, _ dz: Int) -> Bool {
            let a = own[(l * nz + z) * nx + x], b = own[(l * nz + z + dz) * nx + x + dx]
            return a >= 0 && b >= 0 && a != b
        }
        for l in stride(from: 3, to: nl, by: 3) {
            for z in 0..<nz { for x in 0..<nx {
                if x + 1 < nx, seam(l, x, z, 1, 0) { r.seamTotal += 1; if seam(l - 1, x, z, 1, 0) { r.seamAligned += 1 } }
                if z + 1 < nz, seam(l, x, z, 0, 1) { r.seamTotal += 1; if seam(l - 1, x, z, 0, 1) { r.seamAligned += 1 } }
            } }
        }
    }
}
