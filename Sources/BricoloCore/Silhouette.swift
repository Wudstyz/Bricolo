import Foundation
import CoreGraphics
import Vision

public enum SegmentationMethod: String, CaseIterable, Sendable { case auto, plainBackground }

/// Silhouette d'un objet photographié : masque + couleurs d'origine.
public struct Silhouette: Sendable {
    public var width: Int
    public var height: Int
    public var mask: [Bool]
    public var rgba: [UInt8]
    public var minX = 0, minY = 0, maxX = 0, maxY = 0
    public var usedVision = false

    public var bboxW: Int { maxX - minX + 1 }
    public var bboxH: Int { maxY - minY + 1 }
    public var isUsable: Bool { mask.contains(true) && bboxW > 4 && bboxH > 4 }
    @inline(__always) public func inside(_ x: Int, _ y: Int) -> Bool {
        x >= 0 && y >= 0 && x < width && y < height && mask[y * width + x]
    }

    mutating func computeBBox() {
        var x0 = width, y0 = height, x1 = -1, y1 = -1
        for y in 0..<height { for x in 0..<width where mask[y * width + x] {
            x0 = min(x0, x); x1 = max(x1, x); y0 = min(y0, y); y1 = max(y1, y)
        } }
        if x1 < 0 { x0 = 0; y0 = 0; x1 = 0; y1 = 0 }
        minX = x0; maxX = x1; minY = y0; maxY = y1
    }

    /// Image découpée (fond transparent) pour l'aperçu.
    public func cutoutImage() -> CGImage? {
        var px = rgba
        for i in 0..<(width * height) where !mask[i] {
            px[i * 4] = 0; px[i * 4 + 1] = 0; px[i * 4 + 2] = 0; px[i * 4 + 3] = 0
        }
        let full: CGImage? = px.withUnsafeMutableBytes { raw -> CGImage? in
            let ctx = CGContext(data: raw.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            return ctx?.makeImage()
        }
        let pad = 6
        let r = CGRect(x: max(0, minX - pad), y: max(0, minY - pad), width: min(width, bboxW + 2 * pad), height: min(height, bboxH + 2 * pad))
        return full?.cropping(to: r.intersection(CGRect(x: 0, y: 0, width: width, height: height))) ?? full
    }
}

public enum Segmenter {
    static func rasterize(_ image: CGImage, maxDimension: Int) -> (CGImage, [UInt8], Int, Int)? {
        let scale = min(1.0, Double(maxDimension) / Double(max(image.width, image.height)))
        let w = max(8, Int(Double(image.width) * scale)), h = max(8, Int(Double(image.height) * scale))
        var px = [UInt8](repeating: 0, count: w * h * 4)
        let cs = CGColorSpace(name: CGColorSpace.sRGB)!
        let made: CGImage? = px.withUnsafeMutableBytes { raw in
            guard let ctx = CGContext(data: raw.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                      space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
            ctx.interpolationQuality = .high
            ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
            ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            return ctx.makeImage()
        }
        guard let small = made else { return nil }
        return (small, px, w, h)
    }

    public static func silhouette(from image: CGImage, method: SegmentationMethod = .auto,
                                  tolerance: Double = 48, maxDimension: Int = 640) -> Silhouette? {
        guard let (small, px, w, h) = rasterize(image, maxDimension: maxDimension) else { return nil }
        var mask: [Bool]?
        var vision = false
        // Fond bien uniforme : le détourage par fond est plus fidèle que la détection sémantique.
        let uniform = borderSpread(px, w: w, h: h) < 14
        if method == .auto, !uniform, let m = visionMask(small, w: w, h: h) { mask = m; vision = true }
        if mask == nil { mask = backgroundMask(px, w: w, h: h, tolerance: tolerance) }
        var sil = Silhouette(width: w, height: h, mask: mask!, rgba: px)
        sil.usedVision = vision
        clean(&sil)
        sil.computeBBox()
        return sil.isUsable ? sil : nil
    }

    // MARK: planche de personnage (plusieurs vues sur une seule image)

    public struct SheetImport: Sendable {
        public var silhouettes: [Silhouette]
        /// true : grille (une ligne par direction, on garde la 1re image de chaque ligne)
        public var isGrid: Bool
    }

    /// Plages occupées d'un profil 1D, séparées par au moins `minGap` cases vides.
    static func runs(_ occupancy: [Int], minGap: Int) -> [(Int, Int)] {
        var segs: [(Int, Int)] = []
        var i = 0
        let n = occupancy.count
        while i < n {
            if occupancy[i] > 0 {
                var end = i, gap = 0, k = i
                while k < n && gap < minGap { if occupancy[k] > 0 { end = k; gap = 0 } else { gap += 1 }; k += 1 }
                segs.append((i, end)); i = k
            } else { i += 1 }
        }
        return segs
    }

    /// Vues collées par une ombre au sol, des ailes ou un contact : une plage bien plus large que la médiane est coupée au creux
    /// d'occupation le plus net ; une planche en rangée où tout est collé (une seule plage large) est coupée en quatre.
    static func splitMerged(_ segsIn: [(Int, Int)], cols: [Int], width w: Int, height h: Int) -> [(Int, Int)] {
        guard !segsIn.isEmpty else { return segsIn }
        func valley(_ a: Int, _ b: Int, near target: Int, span: Int) -> Int {
            var best = target, bv = Int.max
            for x in max(a + 1, target - span)...min(b - 1, target + span) where cols[x] < bv { bv = cols[x]; best = x }
            return best
        }
        var segs = segsIn
        if segs.count == 1, let s0 = segs.first, Double(s0.1 - s0.0 + 1) > 1.5 * Double(h) {
            // rangée de 4 vues collées : coupes aux creux proches des quarts
            let a = s0.0, b = s0.1, wd = b - a + 1
            let cuts = (1...3).map { valley(a, b, near: a + wd * $0 / 4, span: wd / 10) }
            return [(a, cuts[0] - 1), (cuts[0] + 1, cuts[1] - 1), (cuts[1] + 1, cuts[2] - 1), (cuts[2] + 1, b)]
        }
        let widths = segs.map { $0.1 - $0.0 + 1 }.sorted()
        let median = Double(widths[widths.count / 2])
        guard segs.count >= 2 else { return segs }
        var out = [(Int, Int)]()
        for sg in segs {
            let wd = sg.1 - sg.0 + 1
            if Double(wd) > 1.7 * median {
                let c = valley(sg.0, sg.1, near: (sg.0 + sg.1) / 2, span: wd / 6)
                out.append((sg.0, c - 1)); out.append((c + 1, sg.1))
            } else { out.append(sg) }
        }
        segs = out
        return segs
    }

    /// Découpe une planche en silhouettes : une rangée de vues (gauche → droite) ou une grille de sprites.
    public static func sheetImport(from image: CGImage, method: SegmentationMethod = .auto,
                                   tolerance: Double = 48, maxDimension: Int = 1600) -> SheetImport {
        guard let (small, px, w, h) = rasterize(image, maxDimension: maxDimension) else { return SheetImport(silhouettes: [], isGrid: false) }
        let uniform = borderSpread(px, w: w, h: h) < 14
        var mask: [Bool]?
        if method == .auto, !uniform { mask = visionMask(small, w: w, h: h) }
        let m = mask ?? backgroundMask(px, w: w, h: h, tolerance: tolerance)

        func occupancyCols(_ y0: Int, _ y1: Int) -> [Int] {
            var c = [Int](repeating: 0, count: w)
            for y in y0...y1 { for x in 0..<w where m[y * w + x] { c[x] += 1 } }
            return c
        }
        func views(inRows y0: Int, _ y1: Int, firstOnly: Bool) -> [Silhouette] {
            let cols = occupancyCols(y0, y1)
            var segs = runs(cols, minGap: max(4, w / 80))
            segs = splitMerged(segs, cols: cols, width: w, height: y1 - y0 + 1)
            guard let biggest = segs.map({ cols[$0.0...$0.1].reduce(0, +) }).max() else { return [] }
            var out: [Silhouette] = []
            for seg in segs where cols[seg.0...seg.1].reduce(0, +) * 10 >= biggest {
                let sw = seg.1 - seg.0 + 1, sh = y1 - y0 + 1
                var sm = [Bool](repeating: false, count: sw * sh)
                var srgba = [UInt8](repeating: 255, count: sw * sh * 4)
                for y in 0..<sh { for x in 0..<sw {
                    sm[y * sw + x] = m[(y0 + y) * w + seg.0 + x]
                    for c in 0..<4 { srgba[(y * sw + x) * 4 + c] = px[((y0 + y) * w + seg.0 + x) * 4 + c] }
                } }
                var sil = Silhouette(width: sw, height: sh, mask: sm, rgba: srgba)
                clean(&sil); sil.computeBBox()
                if sil.isUsable { out.append(sil); if firstOnly { break } }
            }
            return out
        }

        // 1) lignes séparées ?
        var rowOcc = [Int](repeating: 0, count: h)
        for y in 0..<h { for x in 0..<w where m[y * w + x] { rowOcc[y] += 1 } }
        let rowSegs = runs(rowOcc, minGap: max(4, h / 80))
        let rowAreas = rowSegs.map { rowOcc[$0.0...$0.1].reduce(0, +) }
        let bigRows = zip(rowSegs, rowAreas).filter { $0.1 * 6 >= (rowAreas.max() ?? 1) }.map { $0.0 }
        if bigRows.count >= 2 {
            let perRow = bigRows.map { views(inRows: $0.0, $0.1, firstOnly: false) }
            if perRow.allSatisfy({ $0.count >= 2 }) || perRow.filter({ $0.count >= 2 }).count >= 2 {
                return SheetImport(silhouettes: perRow.compactMap { $0.first }, isGrid: true)
            }
        }
        // 2) une rangée de vues
        return SheetImport(silhouettes: views(inRows: 0, h - 1, firstOnly: false), isGrid: false)
    }

    /// Compatibilité : liste des vues d'une planche.
    public static func sheetSilhouettes(from image: CGImage, method: SegmentationMethod = .auto,
                                        tolerance: Double = 48, maxDimension: Int = 1600) -> [Silhouette] {
        sheetImport(from: image, method: method, tolerance: tolerance, maxDimension: maxDimension).silhouettes
    }

    static func visionMask(_ img: CGImage, w: Int, h: Int) -> [Bool]? {
        let req = VNGenerateForegroundInstanceMaskRequest()
        let handler = VNImageRequestHandler(cgImage: img, options: [:])
        do {
            try handler.perform([req])
            guard let obs = req.results?.first, !obs.allInstances.isEmpty else { return nil }
            let buf = try obs.generateScaledMaskForImage(forInstances: obs.allInstances, from: handler)
            CVPixelBufferLockBaseAddress(buf, .readOnly)
            defer { CVPixelBufferUnlockBaseAddress(buf, .readOnly) }
            let bw = CVPixelBufferGetWidth(buf), bh = CVPixelBufferGetHeight(buf)
            guard let base = CVPixelBufferGetBaseAddress(buf) else { return nil }
            let stride = CVPixelBufferGetBytesPerRow(buf)
            let fmt = CVPixelBufferGetPixelFormatType(buf)
            var out = [Bool](repeating: false, count: w * h)
            for y in 0..<h {
                let by = min(bh - 1, y * bh / h)
                for x in 0..<w {
                    let bx = min(bw - 1, x * bw / w)
                    switch fmt {
                    case kCVPixelFormatType_OneComponent8:
                        out[y * w + x] = base.load(fromByteOffset: by * stride + bx, as: UInt8.self) > 127
                    case kCVPixelFormatType_OneComponent32Float:
                        out[y * w + x] = base.load(fromByteOffset: by * stride + bx * 4, as: Float.self) > 0.5
                    case kCVPixelFormatType_OneComponent16Half:
                        out[y * w + x] = Float(base.load(fromByteOffset: by * stride + bx * 2, as: Float16.self)) > 0.5
                    default: return nil
                    }
                }
            }
            let count = out.reduce(0) { $0 + ($1 ? 1 : 0) }
            return count > w * h / 400 ? out : nil
        } catch { return nil }
    }

    static func borderSpread(_ px: [UInt8], w: Int, h: Int) -> Double {
        var vals = [[Double]](repeating: [], count: 3)
        func add(_ x: Int, _ y: Int) { let i = (y * w + x) * 4; for k in 0..<3 { vals[k].append(Double(px[i + k])) } }
        for x in 0..<w { add(x, 0); add(x, h - 1) }
        for y in 0..<h { add(0, y); add(w - 1, y) }
        return vals.map { v in
            let m = v.reduce(0, +) / Double(v.count)
            return (v.reduce(0) { $0 + ($1 - m) * ($1 - m) } / Double(v.count)).squareRoot()
        }.max() ?? 99
    }

    /// Fond uni : couleur médiane du pourtour, distance RGB au-delà de `tolerance`.
    static func backgroundMask(_ px: [UInt8], w: Int, h: Int, tolerance: Double) -> [Bool] {
        var rs = [Int](), gs = [Int](), bs = [Int]()
        func add(_ x: Int, _ y: Int) { let i = (y * w + x) * 4; rs.append(Int(px[i])); gs.append(Int(px[i + 1])); bs.append(Int(px[i + 2])) }
        for x in 0..<w { add(x, 0); add(x, h - 1) }
        for y in 0..<h { add(0, y); add(w - 1, y) }
        rs.sort(); gs.sort(); bs.sort()
        let m = rs.count / 2
        let br = Double(rs[m]), bg = Double(gs[m]), bb = Double(bs[m])
        var out = [Bool](repeating: false, count: w * h)
        for i in 0..<(w * h) {
            let dr = Double(px[i * 4]) - br, dg = Double(px[i * 4 + 1]) - bg, db = Double(px[i * 4 + 2]) - bb
            out[i] = (dr * dr + dg * dg + db * db).squareRoot() > tolerance
        }
        return out
    }

    /// Plus grande composante, trous comblés, bords adoucis.
    static func clean(_ s: inout Silhouette) {
        let w = s.width, h = s.height
        var label = [Int32](repeating: 0, count: w * h)
        var best: (Int32, Int) = (0, 0), next: Int32 = 1
        var stack = [Int]()
        for i in 0..<(w * h) where s.mask[i] && label[i] == 0 {
            var n = 0
            stack.append(i); label[i] = next
            while let p = stack.popLast() {
                n += 1
                let x = p % w, y = p / w
                for (dx, dy) in [(1, 0), (-1, 0), (0, 1), (0, -1)] {
                    let nx = x + dx, ny = y + dy
                    if nx >= 0, ny >= 0, nx < w, ny < h, s.mask[ny * w + nx], label[ny * w + nx] == 0 {
                        label[ny * w + nx] = next; stack.append(ny * w + nx)
                    }
                }
            }
            if n > best.1 { best = (next, n) }
            next += 1
        }
        // on garde aussi les morceaux conséquents (objet coupé par une zone de la couleur du fond)
        var sizes = [Int32: Int]()
        for l in label where l != 0 { sizes[l, default: 0] += 1 }
        let keep = Set(sizes.filter { $0.value * 20 >= best.1 }.keys)
        var m = (0..<(w * h)).map { label[$0] != 0 && keep.contains(label[$0]) }
        // combler les trous : le fond relié au bord reste fond
        var bg = [Bool](repeating: false, count: w * h)
        for x in 0..<w { for y in [0, h - 1] where !m[y * w + x] && !bg[y * w + x] { bg[y * w + x] = true; stack.append(y * w + x) } }
        for y in 0..<h { for x in [0, w - 1] where !m[y * w + x] && !bg[y * w + x] { bg[y * w + x] = true; stack.append(y * w + x) } }
        while let p = stack.popLast() {
            let x = p % w, y = p / w
            for (dx, dy) in [(1, 0), (-1, 0), (0, 1), (0, -1)] {
                let nx = x + dx, ny = y + dy
                if nx >= 0, ny >= 0, nx < w, ny < h, !m[ny * w + nx], !bg[ny * w + nx] { bg[ny * w + nx] = true; stack.append(ny * w + nx) }
            }
        }
        for i in 0..<(w * h) where !bg[i] { m[i] = true }
        s.mask = m
    }
}
