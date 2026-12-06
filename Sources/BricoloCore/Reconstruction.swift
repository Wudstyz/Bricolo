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
    public var colorClusters = 12
    public init() {}
}

/// Grille de cases 8 × 8 × 3,2 mm (1 tenon × 1 tenon × 1 plaque).
public struct VoxelModel: Sendable {
    public let nx: Int, nz: Int, nl: Int
    public var filled: [Bool]
    public var rgb: [RGB8]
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
            let m = s.mask[(y - 1) * s.width + x - 1]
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
                    var bestIdx = 0, bestDot = -Double.infinity
                    for (i, v) in infos.enumerated() {
                        let dot = nxv * v.sinT + nzv * v.cosT
                        if dot > bestDot + 1e-9 { bestDot = dot; bestIdx = i }
                    }
                    if bestDot < minDot { continue }
                    let v = infos[bestIdx]
                    let u = X * v.cosT - Z * v.sinT
                    let px = v.cx + u / v.mmPerPx, py = v.bottom - Y / v.mmPerPx
                    let hw = max(1.0, 4 / v.mmPerPx), hh = max(1.0, 1.6 / v.mmPerPx)
                    if let c = sample(v, px: px, py: py, halfW: hw, halfH: hh) { model.rgb[model.idx(ix, iz, l)] = c; seen[model.idx(ix, iz, l)] = true }
                }
            }
        }
        return seen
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
    static func posterizeColors(_ m: inout VoxelModel, clusters k: Int) {
        guard k > 1 else { return }
        let nx = m.nx, nz = m.nz, nl = m.nl
        var idx = [Int](); idx.reserveCapacity(m.filled.count)
        for i in 0..<m.filled.count where m.filled[i] { idx.append(i) }
        guard idx.count > k else { return }
        let pts = idx.map { m.rgb[$0].lab }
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
        var cluster = [Int](repeating: -1, count: m.filled.count)
        for (j, i) in idx.enumerated() { cluster[i] = remap[assign[j]] }
        // Cases isolées : une case dont au moins 5 voisines sur 6 (pleines) partagent une autre famille.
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
                if let (c, v) = votes.max(by: { $0.value < $1.value }), c != cluster[i], v >= 4 || (total <= 5 && v == total && total >= 3) { next[i] = c }
            } } }
            cluster = next
        }
        // Couleur finale : moyenne réelle (RGB) de chaque famille, pour rester fidèle à la photo.
        var acc = [(Double, Double, Double, Double)](repeating: (0, 0, 0, 0), count: k)
        for i in idx { let c = cluster[i]; acc[c].0 += Double(m.rgb[i].r); acc[c].1 += Double(m.rgb[i].g); acc[c].2 += Double(m.rgb[i].b); acc[c].3 += 1 }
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
        var done = seen, queue = [Int](), head = 0
        for i in 0..<seen.count where seen[i] && m.filled[i] { queue.append(i) }
        guard !queue.isEmpty else { return }
        let nx = m.nx, nz = m.nz, nl = m.nl
        while head < queue.count {
            let i = queue[head]; head += 1
            let x = i % nx, z = (i / nx) % nz, l = i / (nx * nz)
            for (dx, dz, dl) in [(1, 0, 0), (-1, 0, 0), (0, 1, 0), (0, -1, 0), (0, 0, 1), (0, 0, -1)] {
                let X = x + dx, Z = z + dz, L = l + dl
                guard X >= 0, Z >= 0, L >= 0, X < nx, Z < nz, L < nl else { continue }
                let j = (L * nz + Z) * nx + X
                if m.filled[j] && !done[j] { done[j] = true; m.rgb[j] = m.rgb[i]; queue.append(j) }
            }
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
