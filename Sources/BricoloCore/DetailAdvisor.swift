import Foundation

/// Estime le nombre de tenons de large nécessaire pour que les détails de la photo (yeux, motifs, liserés…)
/// ne soient pas écrasés : un détail de moins de 2 tenons d'épaisseur devient un carré, comme un rond sur une image pixelisée.
public enum DetailAdvisor {
    public struct Advice: Sendable {
        public var recommendedStuds: Int
        public var smallestDetailPct: Double      // épaisseur du plus petit détail, en % de la largeur de l'objet
        public var detailCount: Int               // nombre de détails significatifs trouvés
    }

    public static func advise(_ s: Silhouette) -> Advice {
        // Travail sur une copie réduite : ~160 px de large pour l'objet.
        let step = max(1, s.bboxW / 160)
        let w = (s.bboxW + step - 1) / step, h = (s.bboxH + step - 1) / step
        var mask = [Bool](repeating: false, count: w * h), bin = [Int32](repeating: -1, count: w * h)
        var area = 0
        for y in 0..<h { for x in 0..<w {
            let sx = s.minX + x * step, sy = s.minY + y * step
            guard s.inside(sx, sy) else { continue }
            mask[y * w + x] = true; area += 1
            let p = (sy * s.width + sx) * 4
            let lab = RGB8(r: s.rgba[p], g: s.rgba[p + 1], b: s.rgba[p + 2]).lab
            // classes de couleur grossières : luminosité par 16, teinte (a, b) par 13
            bin[y * w + x] = Int32((Int(lab.l / 16) + 8) * 10000 + (Int((lab.a + 128) / 13)) * 100 + Int((lab.b + 128) / 13))
        } }
        guard area > 200 else { return Advice(recommendedStuds: 24, smallestDetailPct: 100, detailCount: 0) }
        // composantes connexes de même classe (4 voisins)
        var comp = [Int](repeating: -1, count: w * h), comps = [[Int]]()
        for s0 in 0..<(w * h) where mask[s0] && comp[s0] < 0 {
            var stack = [s0], members = [Int](); comp[s0] = comps.count
            while let i = stack.popLast() {
                members.append(i)
                let x = i % w, y = i / w
                for (dx, dy) in [(1, 0), (-1, 0), (0, 1), (0, -1)] {
                    let X = x + dx, Y = y + dy
                    guard X >= 0, Y >= 0, X < w, Y < h else { continue }
                    let j = Y * w + X
                    if mask[j] && comp[j] < 0 && bin[j] == bin[s0] { comp[j] = comps.count; stack.append(j) }
                }
            }
            comps.append(members)
        }
        // épaisseur d'une composante = 2 × plus grande distance au bord (transformée en distance 4-voisins)
        let minArea = max(12, area * 6 / 1000)
        var thick = [Double]()
        for (ci, members) in comps.enumerated() where members.count >= minArea {
            var d = [Int: Int](), frontier = [Int]()
            for i in members {
                let x = i % w, y = i / w
                var edge = false
                for (dx, dy) in [(1, 0), (-1, 0), (0, 1), (0, -1)] {
                    let X = x + dx, Y = y + dy
                    if X < 0 || Y < 0 || X >= w || Y >= h || comp[Y * w + X] != ci { edge = true; break }
                }
                if edge { d[i] = 1; frontier.append(i) }
            }
            var best = 1, level = 1
            while !frontier.isEmpty {
                level += 1; var next = [Int]()
                for i in frontier {
                    let x = i % w, y = i / w
                    for (dx, dy) in [(1, 0), (-1, 0), (0, 1), (0, -1)] {
                        let X = x + dx, Y = y + dy
                        guard X >= 0, Y >= 0, X < w, Y < h else { continue }
                        let j = Y * w + X
                        if comp[j] == ci && d[j] == nil { d[j] = level; best = level; next.append(j) }
                    }
                }
                frontier = next
            }
            thick.append(Double(2 * best - 1))
        }
        // en dessous de ~3 px, le détail est du bruit de contour (ou hors de portée à 96 tenons)
        let usable = thick.filter { $0 >= 3.3 }.sorted()
        guard !usable.isEmpty else { return Advice(recommendedStuds: 24, smallestDetailPct: 100, detailCount: 0) }
        let t = usable[min(usable.count - 1, usable.count / 5)]     // 20e centile : un détail isolé ne dicte pas tout
        let pct = t / Double(w) * 100
        let studs = Int((2.2 * Double(w) / t).rounded(.up))
        return Advice(recommendedStuds: min(96, max(16, studs)), smallestDetailPct: pct, detailCount: usable.count)
    }
}
