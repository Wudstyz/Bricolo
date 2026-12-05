import Foundation

public enum PaletteMode: String, CaseIterable, Sendable { case reduced, complete, mono }
public enum PieceCap: String, CaseIterable, Sendable { case small, normal, large }

public struct LegoSettings: Sendable {
    public var palette: PaletteMode = .reduced
    public var colorSmoothing = 2        // 0…3 passes de lissage (niveau de détail des couleurs)
    public var paletteSize = 16          // nombre de couleurs de la palette adaptée
    public var hollow = 0                // 0 = plein, 1 ou 2 = épaisseur de coque en tenons
    public var pieceCap: PieceCap = .normal
    public var maxStepPieces = 24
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
    public var top: Int { level + h }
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
}

public struct LegoModel: Sendable {
    public var nx: Int, nz: Int, nl: Int
    public var pieces: [PlacedPiece]
    public var report: SolidityReport
    public var palette: [ColorDef]
}

public enum Legolizer {
    // MARK: palette
    static let reducedIDs = [0, 15, 71, 72, 7, 4, 14, 1, 2, 10, 326, 25, 19, 78, 84, 70, 308, 272, 288, 320, 28, 85, 27, 191, 8]
    static let excluded = ["pearl", "metal", "glitter", "chrome", "opal", "satin", "speckle", "milky", "glow", "flat silver", "flat dark gold", "glow"]

    public static func palette(_ mode: PaletteMode, db: PartsDatabase, meanRGB: RGB8, model: VoxelModel? = nil, size: Int = 16) -> [ColorDef] {
        let ok = db.buildableColors.filter { c in !excluded.contains { c.name.lowercased().contains($0) } }
        switch mode {
        case .reduced:
            // Palette adaptée : les `size` couleurs Lego les plus utiles pour CETTE image.
            if let model {
                var hist = [Int: Int]()
                for i in 0..<model.filled.count where model.filled[i] { hist[model.rgb[i].packed, default: 0] += 1 }
                let labs = ok.map { $0.lab }
                var counts = [Int](repeating: 0, count: ok.count)
                for (key, n) in hist {
                    let lab = RGB8(r: UInt8(key >> 16), g: UInt8((key >> 8) & 255), b: UInt8(key & 255)).lab
                    var best = 0, bd = Double.infinity
                    for (j, l) in labs.enumerated() { let d = l.perceptual(lab); if d < bd { bd = d; best = j } }
                    counts[best] += n
                }
                let total = max(1, counts.reduce(0, +))
                let picked = zip(ok, counts).filter { $0.1 * 400 >= total }.sorted { $0.1 > $1.1 }.prefix(size).map { $0.0 }
                if !picked.isEmpty { return Array(picked) }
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
        var cache = [Int: Int16]()
        var grid = [Int16](repeating: -1, count: model.filled.count)
        for i in 0..<model.filled.count where model.filled[i] {
            let c = model.rgb[i], key = c.packed
            if let v = cache[key] { grid[i] = v; continue }
            let lab = c.lab
            var best = 0, bd = Double.infinity
            for (j, l) in labs.enumerated() { let d = l.perceptual(lab); if d < bd { bd = d; best = j } }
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
        var report = SolidityReport()
        var pieces = [PlacedPiece]()
        for iteration in 0..<8 {
            progress?(0.3 + 0.08 * Double(iteration), L.t("Placement des pièces", "Placing pieces"))
            pieces = tiler.tileAll(grid: grid, variant: iteration % 2)
            let islands = Solidity.islands(pieces: pieces, nx: nx, nz: nz, nl: nl)
            if islands.isEmpty { break }
            progress?(0.35 + 0.08 * Double(iteration), L.t("Vérification de solidité", "Checking solidity"))
            let (b, r) = Solidity.repair(grid: &grid, islands: islands, pieces: pieces, nx: nx, nz: nz, nl: nl, maxBridge: settings.maxBridge)
            report.bridgesAdded += b; report.islandsRemoved += r
            if iteration == 7 { pieces = tiler.tileAll(grid: grid, variant: 0) }
        }
        // dernier garde-fou : toute pièce encore non reliée au sol est retirée
        let leftovers = Solidity.islands(pieces: pieces, nx: nx, nz: nz, nl: nl)
        if !leftovers.isEmpty {
            let drop = Set(leftovers.flatMap { $0 })
            report.islandsRemoved += leftovers.count
            pieces = pieces.filter { !drop.contains($0.id) }
        }
        for i in pieces.indices { pieces[i].id = i }
        Solidity.measure(&report, pieces: pieces, nx: nx, nz: nz, nl: nl)
        progress?(1, L.t("Terminé", "Done"))
        return LegoModel(nx: nx, nz: nz, nl: nl, pieces: pieces, report: report, palette: pal)
    }
}

// MARK: - Placement glouton couche par couche

struct Tiler {
    let nx: Int, nz: Int, nl: Int
    let palette: [ColorDef]
    let tables: [PieceKind: [[Int: PieceChoice]]]   // par indice de palette
    let maxRun = 16

    init(nx: Int, nz: Int, nl: Int, palette: [ColorDef], db: PartsDatabase, cap: PieceCap) {
        self.nx = nx; self.nz = nz; self.nl = nl; self.palette = palette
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

    func tileAll(grid: [Int16], variant: Int) -> [PlacedPiece] {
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
            if levels == 3 {
                for c in 0..<(nx * nz) {
                    let a = grid[l0 * nx * nz + c]
                    if a >= 0, grid[(l0 + 1) * nx * nz + c] == a, grid[(l0 + 2) * nx * nz + c] == a { brickMask[c] = a }
                }
                layer(brickMask, .brick, l0, 3, (b + variant) & 1)
            }
            for k in 0..<levels {
                var m = [Int16](repeating: -1, count: nx * nz)
                for c in 0..<(nx * nz) where brickMask[c] < 0 { m[c] = grid[(l0 + k) * nx * nz + c] }
                layer(m, .plate, l0 + k, 1, (l0 + k + variant) & 1)
            }
        }
        for i in out.indices { out[i].id = i }
        return out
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
    static func islands(pieces: [PlacedPiece], nx: Int, nz: Int, nl: Int) -> [[Int]] {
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
        for p in pieces where p.level == 0 { grounded.insert(find(p.id)) }
        var groups: [Int: [Int]] = [:]
        for p in pieces where !grounded.contains(find(p.id)) { groups[find(p.id), default: []].append(p.id) }
        return Array(groups.values)
    }

    /// Relie les îlots au reste par un pilier court, sinon les supprime.
    static func repair(grid: inout [Int16], islands: [[Int]], pieces: [PlacedPiece], nx: Int, nz: Int, nl: Int, maxBridge: Int) -> (Int, Int) {
        var bridges = 0, removed = 0
        for isl in islands {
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
                if l < 0 { let gap = lo; if gap <= maxBridge, best == nil || gap < best!.gap { best = (gap, x, z, 0, lo - 1, colorIdx) } }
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
