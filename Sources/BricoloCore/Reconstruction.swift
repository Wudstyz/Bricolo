import Foundation

/// Une photo détourée et l'angle de prise de vue (0 = face, 90 = côté droit, 180 = dos, 270 = côté gauche).
public struct PhotoView: Sendable {
    public var silhouette: Silhouette
    public var angle: Int
    public init(silhouette: Silhouette, angle: Int) { self.silhouette = silhouette; self.angle = angle }
}

public enum ScaleSpec: Sendable {
    case heightCM(Double)
    case widthCM(Double)
    case studsWide(Int)
}

public struct ReconstructionSettings: Sendable {
    public var scale: ScaleSpec = .studsWide(24)
    /// profondeur relative à la largeur quand une seule direction est photographiée
    public var depthRatio: Double = 0.6
    public var maxCells = 2_500_000
    /// Arrondit chaque coupe horizontale (l'intersection de silhouettes donne des sections rectangulaires).
    public var roundSections = true
    /// 2 = ellipse parfaite ; plus grand = plus carré.
    public var roundness = 2.3
    /// Reconstruction par réseau (Pixal3D) quand les poids sont installés.
    public var useNeural = true
    /// Nombre de familles de couleurs avant le passage en briques (0 = désactivé).
    public var colorClusters = 8
    public init() {}
}

/// Grille de cases 8 × 8 × 3,2 mm (1 tenon × 1 tenon × 1 plaque).
public struct VoxelModel: Sendable {
    public let nx: Int, nz: Int, nl: Int
    public var filled: [Bool]
    public var rgb: [RGB8]
    /// Forme à reproduire, plus fine que plein/vide : un masque de 32 sous-cases (4 × 4 × 2) par case, bit (sy × 4 + sz) × 4 + sx,
    /// sy = 0 pour la moitié haute. Vide si seul `filled` est connu (alors plein ou vide).
    public var tmask: [UInt32] = []
    /// Peau brute détectée par le réseau 3D : positions (colonne, couche, rangée) en unités de case, par blocs de `shellBlockMM` mm.
    public var shell: [Float] = []
    /// Étalonnage des photos après recalage : angle → (centre horizontal en px, mm par px, bas de l'objet en px). Sert à mesurer l'erreur de reprojection.
    public var viewCal: [Int: [Double]] = [:]
    /// −1 quand le volume a été retourné pour s'accorder aux photos (côtés droite/gauche échangés).
    public var sideSign: Double = 1
    /// Occupation d'origine du réseau (peau seule), avant tout comblement : sert à mesurer l'erreur de profondeur.
    public var rawFilled: [Bool] = []
    /// Cases juste après la conversion de la peau en grille de briques, avant comblement, symétrie et couleurs.
    public var cellsOnly: [Bool] = []
    /// Couleurs lues sur les photos, juste avant le regroupement en familles de couleurs (phase « Couleurs »).
    public var rgbPhoto: [RGB8] = []
    public var shellBlockMM: Float = 0
    public init(nx: Int, nz: Int, nl: Int) {
        self.nx = nx; self.nz = nz; self.nl = nl
        filled = [Bool](repeating: false, count: nx * nz * nl)
        rgb = [RGB8](repeating: RGB8(r: 128, g: 128, b: 128), count: nx * nz * nl)
    }
    @inline(__always) public func idx(_ x: Int, _ z: Int, _ l: Int) -> Int { (l * nz + z) * nx + x }
    @inline(__always) public func isFilled(_ x: Int, _ z: Int, _ l: Int) -> Bool {
        x >= 0 && z >= 0 && l >= 0 && x < nx && z < nz && l < nl && filled[idx(x, z, l)]
    }
    public var count: Int { filled.reduce(0) { $0 + ($1 ? 1 : 0) } }
}

public enum ReconstructionError: Error { case noViews, tooSmall }

public enum Reconstructor {
    /// L'intersection de silhouettes face + côté donne, à chaque hauteur, un ou plusieurs rectangles.
    /// On remplace chaque rectangle par une super-ellipse inscrite : une tête redevient ronde.
    static func roundSections(_ m: inout VoxelModel, exponent: Double) {
        let nx = m.nx, nz = m.nz
        var label = [Int32](repeating: 0, count: nx * nz)
        var stack = [Int]()
        for l in 0..<m.nl {
            for i in 0..<(nx * nz) { label[i] = 0 }
            var next: Int32 = 1
            var removals = [Int]()
            for start in 0..<(nx * nz) where label[start] == 0 && m.filled[l * nx * nz + start] {
                var x0 = nx, x1 = -1, z0 = nz, z1 = -1
                var cells = [Int]()
                stack.append(start); label[start] = next
                while let p = stack.popLast() {
                    cells.append(p)
                    let x = p % nx, z = p / nx
                    x0 = min(x0, x); x1 = max(x1, x); z0 = min(z0, z); z1 = max(z1, z)
                    for (dx, dz) in [(1, 0), (-1, 0), (0, 1), (0, -1)] {
                        let xx = x + dx, zz = z + dz
                        if xx >= 0, zz >= 0, xx < nx, zz < nz, label[zz * nx + xx] == 0, m.filled[l * nx * nz + zz * nx + xx] {
                            label[zz * nx + xx] = next; stack.append(zz * nx + xx)
                        }
                    }
                }
                next += 1
                let w = Double(x1 - x0 + 1), d = Double(z1 - z0 + 1)
                guard w >= 3, d >= 3 else { continue }
                let cx = Double(x0 + x1) / 2, cz = Double(z0 + z1) / 2
                for p in cells {
                    let u = abs(Double(p % nx) - cx) / (w / 2), v = abs(Double(p / nx) - cz) / (d / 2)
                    if pow(u, exponent) + pow(v, exponent) > 1.0 { removals.append(p) }
                }
            }
            for p in removals { m.filled[l * nx * nz + p] = false }
        }
    }

    static let cellXZ = 8.0, cellY = 3.2

    struct ViewInfo {
        let sil: Silhouette
        let cosT: Double, sinT: Double
        let mmPerPx: Double
        let cx: Double, bottom: Double
        let sat: [Int32]     // intégrale : n, r, g, b (4 plans entrelacés)
        let dist: [Float]?
    }

    public static func distanceTransform(_ mask: [Bool], w: Int, h: Int) -> [Float] {
        let inf: Float = 1e6
        var d = mask.map { $0 ? inf : 0 }
        let s2: Float = 1.41421356
        for y in 0..<h { for x in 0..<w where d[y * w + x] > 0 {
            var v = d[y * w + x]
            if x > 0 { v = min(v, d[y * w + x - 1] + 1) }
            if y > 0 { v = min(v, d[(y - 1) * w + x] + 1)
                if x > 0 { v = min(v, d[(y - 1) * w + x - 1] + s2) }
                if x < w - 1 { v = min(v, d[(y - 1) * w + x + 1] + s2) } }
            d[y * w + x] = v
        } }
        for y in stride(from: h - 1, through: 0, by: -1) { for x in stride(from: w - 1, through: 0, by: -1) where d[y * w + x] > 0 {
            var v = d[y * w + x]
            if x < w - 1 { v = min(v, d[y * w + x + 1] + 1) }
            if y < h - 1 { v = min(v, d[(y + 1) * w + x] + 1)
                if x < w - 1 { v = min(v, d[(y + 1) * w + x + 1] + s2) }
                if x > 0 { v = min(v, d[(y + 1) * w + x - 1] + s2) } }
            d[y * w + x] = v
        } }
        return d
    }

    static func integral(_ s: Silhouette) -> [Int32] {
        let w = s.width + 1, h = s.height + 1
        var t = [Int32](repeating: 0, count: w * h * 4)
        for y in 1..<h { for x in 1..<w {
            let px = x - 1, py = y - 1
            // pixels de bord exclus : ils mêlent la couleur de l'objet à celle du fond (halo brun sur des cheveux noirs)
            let m = s.mask[py * s.width + px] && px > 0 && py > 0 && px < s.width - 1 && py < s.height - 1
                && s.mask[py * s.width + px - 1] && s.mask[py * s.width + px + 1] && s.mask[(py - 1) * s.width + px] && s.mask[(py + 1) * s.width + px]
            let p = ((y - 1) * s.width + x - 1) * 4
            let v: [Int32] = m ? [1, Int32(s.rgba[p]), Int32(s.rgba[p + 1]), Int32(s.rgba[p + 2])] : [0, 0, 0, 0]
            for k in 0..<4 {
                t[(y * w + x) * 4 + k] = v[k] + t[((y - 1) * w + x) * 4 + k] + t[(y * w + x - 1) * 4 + k] - t[((y - 1) * w + x - 1) * 4 + k]
            }
        } }
        return t
    }

    static func sample(_ v: ViewInfo, px: Double, py: Double, halfW: Double, halfH: Double) -> RGB8? {
        let w = v.sil.width, h = v.sil.height
        let x0 = max(0, Int((px - halfW).rounded(.down))), x1 = min(w, Int((px + halfW).rounded(.up)) + 1)
        let y0 = max(0, Int((py - halfH).rounded(.down))), y1 = min(h, Int((py + halfH).rounded(.up)) + 1)
        if x1 <= x0 || y1 <= y0 { return nil }
        let W = w + 1
        func g(_ x: Int, _ y: Int, _ k: Int) -> Int { Int(v.sat[(y * W + x) * 4 + k]) }
        var acc = [0, 0, 0, 0]
        for k in 0..<4 { acc[k] = g(x1, y1, k) - g(x0, y1, k) - g(x1, y0, k) + g(x0, y0, k) }
        if acc[0] == 0 { return nil }
        return RGB8(r: UInt8(acc[1] / acc[0]), g: UInt8(acc[2] / acc[0]), b: UInt8(acc[3] / acc[0]))
    }

    /// Couleurs : photo la mieux orientée vers la normale horizontale de la case. Les cases que
    /// aucune photo n'éclaire gardent leur couleur actuelle.
    @discardableResult
    static func colorize(_ model: inout VoxelModel, infos: [ViewInfo], minDot: Double = -.infinity) -> [Bool] {
        var seen = [Bool](repeating: false, count: model.nx * model.nz * model.nl)
        let nx = model.nx, nz = model.nz, nl = model.nl
        let offX = Double(nx) / 2, offZ = Double(nz) / 2
        for l in 0..<nl {
            let Y = (Double(l) + 0.5) * cellY
            for iz in 0..<nz {
                let Z = (Double(iz) + 0.5 - offZ) * cellXZ
                for ix in 0..<nx where model.filled[model.idx(ix, iz, l)] {
                    let X = (Double(ix) + 0.5 - offX) * cellXZ
                    var nxv = 0.0, nzv = 0.0
                    if !model.isFilled(ix - 1, iz, l) { nxv -= 1 }
                    if !model.isFilled(ix + 1, iz, l) { nxv += 1 }
                    if !model.isFilled(ix, iz - 1, l) { nzv -= 1 }
                    if !model.isFilled(ix, iz + 1, l) { nzv += 1 }
                    // Vues triées par orientation ; on prend la meilleure dont le rayon vers l'objectif n'est pas masqué
                    // par une autre partie du modèle (sinon la cape de devant colore la queue de derrière).
                    var order = infos.indices.map { (i: $0, d: nxv * infos[$0].sinT + nzv * infos[$0].cosT) }
                    order.sort { $0.d > $1.d }
                    var bestIdx = -1, bestDot = -Double.infinity
                    var cols = [RGB8]()
                    for o in order where o.d >= minDot {
                        let v = infos[o.i]
                        var blocked = false
                        var t = 0.6
                        while t < 40 {
                            let fx = Double(ix) + 0.5 + v.sinT * t, fz = Double(iz) + 0.5 + v.cosT * t
                            let jx = Int(fx.rounded(.down)), jz = Int(fz.rounded(.down))
                            if jx < 0 || jz < 0 || jx >= nx || jz >= nz { break }
                            if (jx != ix || jz != iz) && model.filled[model.idx(jx, jz, l)] { blocked = true; break }
                            t += 0.5
                        }
                        if blocked { continue }
                        if bestIdx < 0 { bestIdx = o.i; bestDot = o.d }
                        else if o.d > 0.3 {
                            let u2 = X * v.cosT - Z * v.sinT
                            let hw2 = max(1.0, 4 / v.mmPerPx), hh2 = max(1.0, 1.6 / v.mmPerPx)
                            if let c = sample(v, px: v.cx + u2 / v.mmPerPx, py: v.bottom - Y / v.mmPerPx, halfW: hw2, halfH: hh2) { cols.append(c) }
                        }
                    }
                    if bestIdx < 0 { continue }
                    let v = infos[bestIdx]
                    let u = X * v.cosT - Z * v.sinT
                    let px = v.cx + u / v.mmPerPx, py = v.bottom - Y / v.mmPerPx
                    let hw = max(1.0, 4 / v.mmPerPx), hh = max(1.0, 1.6 / v.mmPerPx)
                    if let c = sample(v, px: px, py: py, halfW: hw, halfH: hh) {
                        // Deux photos qui voient la même case en désaccord franc : couleur douteuse, elle sera déduite des voisines.
                        if cols.contains(where: { $0.lab.perceptual(c.lab) > 60 * 60 }) { continue }
                        model.rgb[model.idx(ix, iz, l)] = c; seen[model.idx(ix, iz, l)] = true
                    }
                }
            }
        }
        return seen
    }

    /// Désaccord moyen entre deux photos qui voient la même case (visibles toutes deux, non masquées) : faible quand l'orientation
    /// du volume est la bonne (la face voit la face), forte quand le visage est peint sur le dos.
    static func colourMismatch(_ model: VoxelModel, infos: [ViewInfo]) -> Double {
        let nx = model.nx, nz = model.nz, nl = model.nl
        let offX = Double(nx) / 2, offZ = Double(nz) / 2
        var total = 0.0, n = 0
        for l in stride(from: 0, to: nl, by: 2) {
            let Y = (Double(l) + 0.5) * cellY
            for iz in 0..<nz { for ix in 0..<nx where model.filled[model.idx(ix, iz, l)] {
                var nxv = 0.0, nzv = 0.0
                if !model.isFilled(ix - 1, iz, l) { nxv -= 1 }
                if !model.isFilled(ix + 1, iz, l) { nxv += 1 }
                if !model.isFilled(ix, iz - 1, l) { nzv -= 1 }
                if !model.isFilled(ix, iz + 1, l) { nzv += 1 }
                if nxv == 0 || nzv == 0 { continue }        // case d'angle seulement : deux vues voisines la voient
                let X = (Double(ix) + 0.5 - offX) * cellXZ, Z = (Double(iz) + 0.5 - offZ) * cellXZ
                var cols = [RGB8]()
                for v in infos {
                    let d = nxv * v.sinT + nzv * v.cosT
                    if d < 0.5 { continue }
                    var blocked = false, t = 0.6
                    while t < 40 {
                        let jx = Int((Double(ix) + 0.5 + v.sinT * t).rounded(.down)), jz = Int((Double(iz) + 0.5 + v.cosT * t).rounded(.down))
                        if jx < 0 || jz < 0 || jx >= nx || jz >= nz { break }
                        if (jx != ix || jz != iz) && model.filled[model.idx(jx, jz, l)] { blocked = true; break }
                        t += 0.5
                    }
                    if blocked { continue }
                    let u = X * v.cosT - Z * v.sinT
                    if let c = sample(v, px: v.cx + u / v.mmPerPx, py: v.bottom - Y / v.mmPerPx, halfW: max(1.0, 4 / v.mmPerPx), halfH: max(1.0, 1.6 / v.mmPerPx)) { cols.append(c) }
                }
                if cols.count >= 2 { total += min(60.0, cols[0].lab.perceptual(cols[1].lab).squareRoot()); n += 1 }
            } }
        }
        return n > 20 ? total / Double(n) : 0
    }

    /// Filtre bilatéral 3D : chaque case prend la moyenne de ses 26 voisines pleines dont la couleur est proche
    /// (distance Lab < `threshold`). Les zones homogènes (vêtement ombré, chapeau) deviennent uniformes ;
    /// les contours nets (yeux, bordures) ne sont pas mélangés.
    static func denoiseColors(_ m: inout VoxelModel, passes: Int = 3, threshold: Double = 24) {
        let nx = m.nx, nz = m.nz, nl = m.nl
        let t2 = threshold * threshold
        for _ in 0..<passes {
            let labs = m.rgb.map { $0.lab }
            var out = m.rgb
            for l in 0..<nl { for z in 0..<nz { for x in 0..<nx {
                let i = (l * nz + z) * nx + x
                guard m.filled[i] else { continue }
                var r = 0.0, g = 0.0, b = 0.0, w = 0.0
                for dl in -1...1 { for dz in -1...1 { for dx in -1...1 {
                    let X = x + dx, Z = z + dz, L = l + dl
                    guard X >= 0, Z >= 0, L >= 0, X < nx, Z < nz, L < nl else { continue }
                    let j = (L * nz + Z) * nx + X
                    guard m.filled[j] else { continue }
                    let d = labs[i].distance2(labs[j])
                    if d < t2 {
                        let wt = 1 - d / t2 + (j == i ? 1 : 0)
                        r += Double(m.rgb[j].r) * wt; g += Double(m.rgb[j].g) * wt; b += Double(m.rgb[j].b) * wt; w += wt
                    }
                } } }
                if w > 0 { out[i] = RGB8(r: UInt8(r / w), g: UInt8(g / w), b: UInt8(b / w)) }
            } } }
            m.rgb = out
        }
    }

    /// Regroupe les couleurs en `clusters` familles (k-means en Lab), puis supprime les cases isolées d'une autre famille.
    /// Un vêtement blanc ombré devient une seule famille ; un chapeau noir à reflets gris aussi. Les détails de plus d'une case
    /// (yeux, motifs) survivent. Les briques adoptent ensuite une couleur par famille.
    static func posterizeColors(_ m: inout VoxelModel, clusters k: Int, lightness: Double? = nil) {
        guard k > 1 else { return }
        let nx = m.nx, nz = m.nz, nl = m.nl
        var idx = [Int](); idx.reserveCapacity(m.filled.count)
        for i in 0..<m.filled.count where m.filled[i] { idx.append(i) }
        guard idx.count > k else { return }
        // Une ombre n'est pas une couleur : c'est de la lumière en moins. On regroupe donc surtout selon la teinte, la clarté ne
        // comptant que pour une fraction (BRICOLO_LW, 0.45 par défaut ; 1 = ancien comportement).
        let lw = lightness ?? Double(ProcessInfo.processInfo.environment["BRICOLO_LW"] ?? "") ?? 0.6
        func flat(_ c: Lab) -> Lab { Lab(l: 55 + (c.l - 55) * lw, a: c.a, b: c.b) }
        let pts = idx.map { flat(m.rgb[$0].lab) }
        // k-means++ déterministe : on part de la couleur moyenne, puis la plus éloignée des centres déjà choisis.
        var centers = [Lab]()
        var mean = (l: 0.0, a: 0.0, b: 0.0)
        for p in pts { mean.l += p.l; mean.a += p.a; mean.b += p.b }
        let nPts = Double(pts.count)
        centers.append(Lab(l: mean.l / nPts, a: mean.a / nPts, b: mean.b / nPts))
        var dmin = pts.map { $0.perceptual(centers[0]) }
        while centers.count < k {
            // la plus éloignée parmi un échantillon régulier (rapide, stable)
            var best = 0, bd = -1.0
            for i in stride(from: 0, to: pts.count, by: max(1, pts.count / 4000)) where dmin[i] > bd { bd = dmin[i]; best = i }
            centers.append(pts[best])
            for i in 0..<pts.count { dmin[i] = min(dmin[i], pts[i].perceptual(centers[centers.count - 1])) }
        }
        var assign = [Int](repeating: 0, count: pts.count)
        for _ in 0..<10 {
            var sum = [(Double, Double, Double, Double)](repeating: (0, 0, 0, 0), count: k)
            for (i, p) in pts.enumerated() {
                var b = 0, bd = Double.infinity
                for (c, ce) in centers.enumerated() { let d = p.perceptual(ce); if d < bd { bd = d; b = c } }
                assign[i] = b
                sum[b].0 += p.l; sum[b].1 += p.a; sum[b].2 += p.b; sum[b].3 += 1
            }
            for c in 0..<k where sum[c].3 > 0 { centers[c] = Lab(l: sum[c].0 / sum[c].3, a: sum[c].1 / sum[c].3, b: sum[c].2 / sum[c].3) }
        }
        // Familles trop proches : fusionnées (un gris foncé et un gris un peu moins foncé n'ont pas à devenir deux briques).
        var remap = Array(0..<k)
        for i in 0..<k { for j in (i + 1)..<k where remap[j] == j && remap[i] == i && centers[i].distance2(centers[j]) < 11 * 11 { remap[j] = i } }
        // Petites familles (reflets, ombres : moins de 3 % des cases) proches d'une grande : absorbées. Un reflet clair sur une tête
        // bleue ne doit pas devenir une brique grise ; un détail de teinte franchement différente (antenne, yeux) est conservé.
        var sizes = [Int](repeating: 0, count: k)
        for j in 0..<idx.count { sizes[remap[assign[j]]] += 1 }
        let small = max(1, idx.count * 3 / 100)
        for c in 0..<k where remap[c] == c && sizes[c] > 0 && sizes[c] < small {
            var bestD = Double.infinity, bestC = -1
            for o in 0..<k where remap[o] == o && o != c && sizes[o] >= small {
                let d = centers[c].distance2(centers[o])
                if d < bestD { bestD = d; bestC = o }
            }
            if bestC >= 0, bestD < 30 * 30 { remap[c] = bestC; sizes[bestC] += sizes[c]; sizes[c] = 0 }
        }
        for c in 0..<k where remap[c] != c && remap[remap[c]] != remap[c] { remap[c] = remap[remap[c]] }
        var cluster = [Int](repeating: -1, count: m.filled.count)
        for (j, i) in idx.enumerated() { cluster[i] = remap[assign[j]] }
        // Étiquetage global (champ de Markov) : chaque case choisit la famille qui minimise
        //   écart à sa couleur observée  +  λ × nombre de voisines (6) d'une autre famille.
        // Une seule énergie remplace la pile de filtres : un détail n'est conservé que si les photos le soutiennent plus que le lissage ne le coûte.
        let env = ProcessInfo.processInfo.environment
        if env["BRICOLO_NOMRF"] != nil {
            for _ in 0..<3 {
                var next = cluster
                for l in 0..<nl { for z in 0..<nz { for x in 0..<nx {
                    let i = (l * nz + z) * nx + x
                    guard cluster[i] >= 0 else { continue }
                    var votes = [Int: Int](), total = 0
                    for (dx, dz, dl) in [(1, 0, 0), (-1, 0, 0), (0, 1, 0), (0, -1, 0), (0, 0, 1), (0, 0, -1)] {
                        let X = x + dx, Z = z + dz, L = l + dl
                        guard X >= 0, Z >= 0, L >= 0, X < nx, Z < nz, L < nl else { continue }
                        let c = cluster[(L * nz + Z) * nx + X]
                        if c >= 0 { votes[c, default: 0] += 1; total += 1 }
                    }
                    if let (c, v) = votes.max(by: { $0.value != $1.value ? $0.value < $1.value : $0.key > $1.key }), c != cluster[i], v >= 4 || (total <= 5 && v == total && total >= 3) || (votes[cluster[i]] == nil && total >= 3 && v >= 2) { next[i] = c }
                } } }
                cluster = next
            }
        } else {
            let lambda = Double(env["BRICOLO_LAMBDA"] ?? "") ?? 3.0
            let labels = Array(Set(idx.map { cluster[$0] })).sorted()
            let obs = (0..<m.filled.count).map { m.filled[$0] ? flat(m.rgb[$0].lab) : Lab(l: 0, a: 0, b: 0) }
            // coût de donnée : écart ΔE / 10, précalculé par case et par famille
            var data = [Float](repeating: 0, count: m.filled.count * k)
            for i in idx { for c in labels { data[i * k + c] = Float(obs[i].perceptual(centers[c]).squareRoot() / 10) } }
            let nb = [(1, 0, 0), (-1, 0, 0), (0, 1, 0), (0, -1, 0), (0, 0, 1), (0, 0, -1)]
            for _ in 0..<10 {
                var changed = 0
                for l in 0..<nl { for z in 0..<nz { for x in 0..<nx {
                    let i = (l * nz + z) * nx + x
                    guard cluster[i] >= 0 else { continue }
                    var nbs = [Int]()
                    for (dx, dz, dl) in nb {
                        let X = x + dx, Z = z + dz, L = l + dl
                        guard X >= 0, Z >= 0, L >= 0, X < nx, Z < nz, L < nl else { continue }
                        let c = cluster[(L * nz + Z) * nx + X]
                        if c >= 0 { nbs.append(c) }
                    }
                    var best = cluster[i], bestE = Double.infinity
                    for c in labels {
                        var e = Double(data[i * k + c])
                        for n in nbs where n != c { e += lambda }
                        if e < bestE - 1e-9 { bestE = e; best = c }
                    }
                    if best != cluster[i] { cluster[i] = best; changed += 1 }
                } } }
                if changed == 0 { break }
            }
        }
        // Couleur finale : la teinte « éclairée » de chaque famille. Les cases plus sombres que la médiane de la famille sont des
        // ombres portées ou des zones peu éclairées ; les compter ferait une couleur ternie qui n'existe pas sur l'objet.
        var acc = [(Double, Double, Double, Double)](repeating: (0, 0, 0, 0), count: k)
        if env["BRICOLO_NOVIVID"] != nil {
            for i in idx { let c = cluster[i]; acc[c].0 += Double(m.rgb[i].r); acc[c].1 += Double(m.rgb[i].g); acc[c].2 += Double(m.rgb[i].b); acc[c].3 += 1 }
        } else {
            // Classement : éclairé ET franc. L'ombre (sombre) comme le reflet/joint délavé (peu saturé) sont écartés.
            var members = [[(l: Double, i: Int)]](repeating: [], count: k)
            for i in idx { let lab = m.rgb[i].lab; members[cluster[i]].append((lab.l * 0.5 + (lab.a * lab.a + lab.b * lab.b).squareRoot(), i)) }
            for c in 0..<k where !members[c].isEmpty {
                var use = members[c].sorted { $0.l > $1.l }
                use = Array(use.prefix(max(1, use.count * 45 / 100)))
                for e in use { let i = e.i; acc[c].0 += Double(m.rgb[i].r); acc[c].1 += Double(m.rgb[i].g); acc[c].2 += Double(m.rgb[i].b); acc[c].3 += 1 }
            }
        }
        for i in idx {
            let c = cluster[i], n = max(1, acc[c].3)
            var r = acc[c].0 / n, g = acc[c].1 / n, b = acc[c].2 / n
            // Il n'existe pas de brique entre le noir et le gris foncé : un charbon (L < 36) va franchement vers le noir,
            // sinon il oscille entre les deux d'une case à l'autre.
            let lab = RGB8(r: UInt8(r), g: UInt8(g), b: UInt8(b)).lab
            if lab.l < 36 && (lab.a * lab.a + lab.b * lab.b).squareRoot() < 14 { r *= 0.5; g *= 0.5; b *= 0.5 }
            m.rgb[i] = RGB8(r: UInt8(r), g: UInt8(g), b: UInt8(b))
        }
    }

    /// Les cases que aucune photo ne voit prennent la couleur de la case colorée la plus proche
    /// (le réseau invente des teintes pastel peu fiables : mieux vaut prolonger les vraies couleurs).
    static func propagateColors(_ m: inout VoxelModel, seen: [Bool]) {
        var done = seen
        let nx = m.nx, nz = m.nz, nl = m.nl
        var frontier = [Int]()
        for i in 0..<seen.count where seen[i] && m.filled[i] { frontier.append(i) }
        guard !frontier.isEmpty else { return }
        let dirs = [(1, 0, 0), (-1, 0, 0), (0, 1, 0), (0, -1, 0), (0, 0, 1), (0, 0, -1)]
        // Couche par couche : une case prend la couleur la plus fréquente parmi ses voisines déjà colorées
        // (et non celle du premier voisin rencontré : une cape voisine ne doit pas teindre une queue).
        while !frontier.isEmpty {
            var cand = [Int: [RGB8]]()
            for i in frontier {
                let x = i % nx, z = (i / nx) % nz, l = i / (nx * nz)
                for (dx, dz, dl) in dirs {
                    let X = x + dx, Z = z + dz, L = l + dl
                    guard X >= 0, Z >= 0, L >= 0, X < nx, Z < nz, L < nl else { continue }
                    let j = (L * nz + Z) * nx + X
                    if m.filled[j] && !done[j] { cand[j, default: []].append(m.rgb[i]) }
                }
            }
            var next = [Int]()
            for (j, cols) in cand {
                // regroupement grossier (32 niveaux par canal) pour trouver la couleur dominante
                var bins = [Int: (n: Int, r: Int, g: Int, b: Int)]()
                for c in cols {
                    let k = Int(c.r >> 5) << 6 | Int(c.g >> 5) << 3 | Int(c.b >> 5)
                    var e = bins[k] ?? (0, 0, 0, 0); e.n += 1; e.r += Int(c.r); e.g += Int(c.g); e.b += Int(c.b); bins[k] = e
                }
                let top = bins.values.max(by: { $0.n != $1.n ? $0.n < $1.n : ($0.r + $0.g + $0.b) < ($1.r + $1.g + $1.b) })!
                m.rgb[j] = RGB8(r: UInt8(top.r / top.n), g: UInt8(top.g / top.n), b: UInt8(top.b / top.n))
                next.append(j)
            }
            for j in next { done[j] = true }
            frontier = next.sorted()
        }
    }

    public static func reconstruct(views: [PhotoView], settings: ReconstructionSettings) throws -> VoxelModel {
        guard !views.isEmpty else { throw ReconstructionError.noViews }
        let front = views.first { $0.angle % 180 == 0 } ?? views[0]
        let ref = front.silhouette
        let refW = Double(ref.bboxW), refH = Double(ref.bboxH)
        let heightMM: Double
        switch settings.scale {
        case .heightCM(let cm): heightMM = cm * 10
        case .widthCM(let cm): heightMM = cm * 10 * refH / refW
        case .studsWide(let n): heightMM = Double(n) * cellXZ * refH / refW
        }
        var infos = [ViewInfo]()
        for v in views {
            let s = v.silhouette
            let th = Double(v.angle) * .pi / 180
            let mm = heightMM / Double(s.bboxH)
            infos.append(ViewInfo(sil: s, cosT: cos(th), sinT: sin(th), mmPerPx: mm,
                                  cx: Double(s.minX + s.maxX + 1) / 2, bottom: Double(s.maxY + 1), sat: integral(s), dist: nil))
        }
        func widthMM(_ i: ViewInfo) -> Double { Double(i.sil.bboxW) * i.mmPerPx }
        let hasA = views.contains { $0.angle % 180 == 0 }, hasB = views.contains { $0.angle % 180 == 90 }
        var extX = infos.enumerated().filter { views[$0.offset].angle % 180 == 0 }.map { widthMM($0.element) }.max() ?? 0
        var extZ = infos.enumerated().filter { views[$0.offset].angle % 180 == 90 }.map { widthMM($0.element) }.max() ?? 0
        if !hasB { extZ = extX * settings.depthRatio }
        if !hasA { extX = extZ * settings.depthRatio }
        var nx = max(1, Int((extX / cellXZ).rounded())), nz = max(1, Int((extZ / cellXZ).rounded()))
        var nl = max(3, Int((heightMM / cellY).rounded()))
        // Limite de taille : on réduit l'échelle si la grille dépasse le budget.
        while nx * nz * nl > settings.maxCells && nx > 4 { nx -= 1; nz = max(1, Int(Double(nz) * Double(nx) / Double(nx + 1))); nl = max(3, nl * nx / (nx + 1)) }
        guard nx >= 1, nl >= 3 else { throw ReconstructionError.tooSmall }

        // Gonflage (profil en coussin) pour la direction non photographiée.
        let inflateAxisIsZ = hasA && !hasB
        let inflateAxisIsX = hasB && !hasA
        let refIdx = views.firstIndex { $0.angle % 180 == (inflateAxisIsX ? 90 : 0) } ?? 0
        let refInfo = infos[refIdx]
        let distField = (inflateAxisIsZ || inflateAxisIsX) ? distanceTransform(refInfo.sil.mask, w: refInfo.sil.width, h: refInfo.sil.height) : []
        let depthTotal = inflateAxisIsZ ? Double(nz) * cellXZ : Double(nx) * cellXZ

        var model = VoxelModel(nx: nx, nz: nz, nl: nl)
        let offX = Double(nx) / 2, offZ = Double(nz) / 2
        for l in 0..<nl {
            let Y = (Double(l) + 0.5) * cellY
            for iz in 0..<nz {
                let Z = (Double(iz) + 0.5 - offZ) * cellXZ
                for ix in 0..<nx {
                    let X = (Double(ix) + 0.5 - offX) * cellXZ
                    var ok = true
                    for v in infos {
                        let u = X * v.cosT - Z * v.sinT
                        let px = v.cx + u / v.mmPerPx, py = v.bottom - Y / v.mmPerPx
                        if !v.sil.inside(Int(px.rounded(.down)), Int(py.rounded(.down))) { ok = false; break }
                    }
                    if ok && (inflateAxisIsZ || inflateAxisIsX) {
                        let v = refInfo
                        let u = X * v.cosT - Z * v.sinT
                        let px = Int((v.cx + u / v.mmPerPx).rounded(.down)), py = Int((v.bottom - Y / v.mmPerPx).rounded(.down))
                        let d = Double(distField[py * v.sil.width + px]) * v.mmPerPx
                        let R = depthTotal / 2
                        let t = min(1, d / R)
                        let half = max(cellXZ / 2, R * (1 - (1 - t) * (1 - t)).squareRoot())
                        let off = inflateAxisIsZ ? abs(Z) : abs(X)
                        if off > half { ok = false }
                    }
                    if ok { model.filled[model.idx(ix, iz, l)] = true }
                }
            }
        }
        if settings.roundSections && hasA && hasB { roundSections(&model, exponent: settings.roundness) }
        colorize(&model, infos: infos)
        posterizeColors(&model, clusters: settings.colorClusters)
        return model
    }
}

public enum SheetLayout {
    /// Angles des vues d'une planche.
    /// Rangée : face, côté, dos, côté opposé (gauche → droite). Grille : face, dos, côté, côté opposé (haut → bas).
    /// Le sens du profil (regarde à gauche ou à droite) est deviné en gardant l'orientation
    /// qui conserve le plus de volume en croisant la face et le profil.
    public static func assignAngles(_ views: [Silhouette], isGrid: Bool = false) -> [Int] {
        guard views.count >= 2 else { return views.isEmpty ? [] : [0] }
        let sideIndex = isGrid ? 2 : 1
        func volume(side angle: Int) -> Int {
            guard views.count > sideIndex else { return 0 }
            var rs = ReconstructionSettings(); rs.scale = .studsWide(14)
            let v = [PhotoView(silhouette: views[0], angle: 0), PhotoView(silhouette: views[sideIndex], angle: angle)]
            return (try? Reconstructor.reconstruct(views: v, settings: rs).count) ?? 0
        }
        let side = volume(side: 90) >= volume(side: 270) ? 90 : 270
        let opposite = side == 90 ? 270 : 90
        if isGrid {
            switch views.count {
            case 2: return [0, 180]
            case 3: return [0, 180, side]
            default: return [0, 180, side, opposite]
            }
        }
        switch views.count {
        case 2: return [0, side]
        case 3: return [0, side, 180]
        default: return [0, side, 180, opposite]
        }
    }
}
