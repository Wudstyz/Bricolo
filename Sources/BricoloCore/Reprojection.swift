import Foundation

/// Erreur de reprojection : on « photographie » le modèle en briques depuis chaque photo d'origine (projection orthographique,
/// première brique rencontrée) et on compare à la photo. Mesure objective, indépendante de l'œil : sert à valider chaque amélioration
/// sur tous les modèles de test d'un coup.
public enum Reprojection {
    public struct ViewScore: Sendable { public var angle: Int; public var iou: Double; public var deltaE: Double; public var wrongPct: Double }

    public static func score(model: LegoModel, volume: VoxelModel, views: [PhotoView], db: PartsDatabase) -> [ViewScore] {
        let nx = model.nx, nz = model.nz, nl = model.nl
        var color = [Int16](repeating: -1, count: nx * nz * nl)
        for p in model.pieces { for l in p.level..<min(nl, p.top) { for z in p.z..<(p.z + p.d) { for x in p.x..<(p.x + p.w) { color[(l * nz + z) * nx + x] = Int16(p.colorID) } } } }
        let offX = Double(nx) / 2, offZ = Double(nz) / 2
        var out = [ViewScore]()
        for v in views {
            guard let cal = volume.viewCal[v.angle], cal.count == 3 else { continue }
            let th = Double(v.angle) * .pi / 180, c = cos(th), s = sin(th) * volume.sideSign
            let sil = v.silhouette, sat = Reconstructor.integral(sil)
            let info = Reconstructor.ViewInfo(sil: sil, cosT: c, sinT: s, mmPerPx: cal[1], cx: cal[0], bottom: cal[2], sat: sat, dist: nil)
            var inter = 0, proj = 0, photoOnly = 0, dE = 0.0, wrong = 0, compared = 0
            for l in 0..<nl {
                // première case rencontrée par colonne de visée
                var front = [Int: (depth: Double, col: Int16)]()
                for iz in 0..<nz { for ix in 0..<nx {
                    let ci = color[(l * nz + iz) * nx + ix]
                    guard ci >= 0 else { continue }
                    let X = (Double(ix) + 0.5 - offX) * Reconstructor.cellXZ, Z = (Double(iz) + 0.5 - offZ) * Reconstructor.cellXZ
                    let k = Int(((X * c - Z * s) / Reconstructor.cellXZ).rounded(.down)), d = X * s + Z * c
                    if front[k] == nil || d > front[k]!.depth { front[k] = (d, ci) }
                } }
                let Y = (Double(l) + 0.5) * Reconstructor.cellY
                let py = Int(info.bottom - Y / info.mmPerPx)
                var rendered = Set<Int>()
                for (k, e) in front {
                    rendered.insert(k)
                    proj += 1
                    let px = Int(info.cx + (Double(k) + 0.5) * Reconstructor.cellXZ / info.mmPerPx)
                    guard px >= 0, py >= 0, px < sil.width, py < sil.height, sil.mask[py * sil.width + px] else { continue }
                    inter += 1
                    if let ph = Reconstructor.sample(info, px: Double(px), py: Double(py), halfW: max(1, 4 / info.mmPerPx), halfH: max(1, 1.6 / info.mmPerPx)), let cd = db.colors[Int(e.col)] {
                        let d = ph.lab.perceptual(cd.rgb.lab).squareRoot()
                        dE += d; compared += 1
                        if d > 30 { wrong += 1 }
                    }
                }
                // colonnes de la photo non couvertes par le modèle
                if py >= 0, py < sil.height {
                    for k in -nx...nx where !rendered.contains(k) {
                        let px = Int(info.cx + (Double(k) + 0.5) * Reconstructor.cellXZ / info.mmPerPx)
                        if px >= 0, px < sil.width, sil.mask[py * sil.width + px] { photoOnly += 1 }
                    }
                }
            }
            let union = proj + photoOnly
            out.append(ViewScore(angle: v.angle, iou: union > 0 ? Double(inter) / Double(union) : 0,
                                 deltaE: compared > 0 ? dE / Double(compared) : 0, wrongPct: compared > 0 ? 100 * Double(wrong) / Double(compared) : 0))
        }
        return out.sorted { $0.angle < $1.angle }
    }

    /// Erreur de profondeur : pour chaque colonne de visée (4 directions de la grille), profondeur de la première brique du plan
    /// comparée à celle de la peau d'origine du réseau. Un plan qui « extrude » les silhouettes (ailes qui partent de l'avant,
    /// renfoncements comblés) a une erreur élevée ; un plan fidèle au relief détecté a une erreur proche de zéro.
    public struct DepthScore: Sendable { public var meanCells: Double; public var farPct: Double }
    public static func depth(model: LegoModel, volume: VoxelModel) -> DepthScore? {
        let nx = model.nx, nz = model.nz, nl = model.nl
        guard volume.rawFilled.count == nx * nz * nl, volume.nx == nx, volume.nz == nz, volume.nl == nl else { return nil }
        var fin = [Bool](repeating: false, count: nx * nz * nl)
        for p in model.pieces { for l in p.level..<min(nl, p.top) { for z in p.z..<(p.z + p.d) { for x in p.x..<(p.x + p.w) { fin[(l * nz + z) * nx + x] = true } } } }
        let raw = volume.rawFilled
        var sum = 0.0, n = 0, far = 0
        func first(_ g: [Bool], _ l: Int, _ a: Int, _ dir: Int, _ alongX: Bool) -> Int? {
            // alongX : on avance en x pour un z fixé (a) ; sinon en z pour un x fixé
            let len = alongX ? nx : nz
            for t in 0..<len {
                let k = dir > 0 ? t : len - 1 - t
                let idx = alongX ? (l * nz + a) * nx + k : (l * nz + k) * nx + a
                if g[idx] { return t }
            }
            return nil
        }
        for l in 0..<nl {
            for dir in [1, -1] {
                for a in 0..<nz { if let r = first(raw, l, a, dir, true) { let f = first(fin, l, a, dir, true) ?? r; let d = abs(f - r); sum += Double(d); n += 1; if d >= 2 { far += 1 } } }
                for a in 0..<nx { if let r = first(raw, l, a, dir, false) { let f = first(fin, l, a, dir, false) ?? r; let d = abs(f - r); sum += Double(d); n += 1; if d >= 2 { far += 1 } } }
            }
        }
        return n > 0 ? DepthScore(meanCells: sum / Double(n), farPct: 100 * Double(far) / Double(n)) : nil
    }

    /// Fidélité du volume corrigé à la peau détectée par le réseau (jugée parfaite) :
    /// `recall` = part des blocs de peau dont la case est restée pleine ; `invented` = part des cases de surface sans aucun bloc de peau à moins d'une case.
    public struct ShapeFidelity: Sendable { public var recall: Double; public var invented: Double }
    public static func shapeFidelity(_ v: VoxelModel) -> ShapeFidelity? {
        guard !v.shell.isEmpty else { return nil }
        let nx = v.nx, nz = v.nz, nl = v.nl
        var near = [Bool](repeating: false, count: v.filled.count)
        var hit = 0, tot = 0
        for i in stride(from: 0, to: v.shell.count, by: 3) {
            let ix = Int(v.shell[i]), l = Int(v.shell[i + 1]), iz = Int(v.shell[i + 2])
            guard ix >= 0, iz >= 0, l >= 0, ix < nx, iz < nz, l < nl else { continue }
            tot += 1; if v.filled[(l * nz + iz) * nx + ix] { hit += 1 }
            for dl in -1...1 { for dz in -1...1 { for dx in -1...1 {
                let X = ix + dx, Z = iz + dz, L = l + dl
                if X >= 0, Z >= 0, L >= 0, X < nx, Z < nz, L < nl { near[(L * nz + Z) * nx + X] = true }
            } } }
        }
        var surf = 0, bad = 0
        for l in 0..<nl { for z in 0..<nz { for x in 0..<nx where v.filled[(l * nz + z) * nx + x] {
            let open = !v.isFilled(x - 1, z, l) || !v.isFilled(x + 1, z, l) || !v.isFilled(x, z - 1, l) || !v.isFilled(x, z + 1, l) || !v.isFilled(x, z, l - 1) || !v.isFilled(x, z, l + 1)
            guard open else { continue }
            surf += 1; if !near[(l * nz + z) * nx + x] { bad += 1 }
        } } }
        return ShapeFidelity(recall: tot > 0 ? Double(hit) / Double(tot) : 0, invented: surf > 0 ? Double(bad) / Double(surf) : 0)
    }
}
