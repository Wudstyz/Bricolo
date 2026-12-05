import Foundation
import CoreML

public enum NeuralError: Error { case modelsMissing, badOutput, noObject }

/// Reconstruction par apprentissage : un réseau (type TripoSR) devine la forme 3D complète depuis une seule vue.
/// Il comprend qu'un éventail est un objet fin, qu'une tête est ronde, etc. Fonctionne hors-ligne via Core ML.
public final class NeuralShape: @unchecked Sendable {
    public static let encoderName = "TripoEncoder", decoderName = "TripoDecoder"
    static let radius = 0.87, imageSize = 512, planeCount = 3, planeChannels = 40, planeRes = 64, chunk = 32768

    public static func modelsDirectory() -> URL {
        if let p = ProcessInfo.processInfo.environment["BRICOLO_MODELS"] { return URL(fileURLWithPath: p) }
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("Bricolo/Models", isDirectory: true)
    }
    static func source(_ name: String) -> URL? {
        let d = modelsDirectory()
        for ext in ["mlmodelc", "mlpackage"] {
            let u = d.appendingPathComponent("\(name).\(ext)")
            if FileManager.default.fileExists(atPath: u.path) { return u }
        }
        return nil
    }
    public static var isAvailable: Bool { source(encoderName) != nil && source(decoderName) != nil }

    static func load(_ name: String, units: MLComputeUnits) throws -> MLModel {
        guard var url = source(name) else { throw NeuralError.modelsMissing }
        if url.pathExtension == "mlpackage" {          // compilé une fois, puis conservé à côté
            let compiled = url.deletingPathExtension().appendingPathExtension("mlmodelc")
            let tmp = try MLModel.compileModel(at: url)
            try? FileManager.default.removeItem(at: compiled)
            try FileManager.default.moveItem(at: tmp, to: compiled)
            url = compiled
        }
        let cfg = MLModelConfiguration(); cfg.computeUnits = units
        return try MLModel(contentsOf: url, configuration: cfg)
    }

    let encoder: MLModel, decoder: MLModel
    public init() throws {
        encoder = try Self.load(Self.encoderName, units: .all)
        decoder = try Self.load(Self.decoderName, units: .cpuAndGPU)
    }

    /// Image d'entrée 512×512 : objet centré sur 85 % du cadre, fond gris uni (comme à l'entraînement).
    static func prepareImage(_ s: Silhouette) -> MLMultiArray? {
        let bw = s.bboxW, bh = s.bboxH
        guard bw > 4, bh > 4 else { return nil }
        let n = imageSize
        let scale = Double(n) * 0.85 / Double(max(bw, bh))
        let outW = Int(Double(bw) * scale), outH = Int(Double(bh) * scale)
        let ox = (n - outW) / 2, oy = (n - outH) / 2
        guard let arr = try? MLMultiArray(shape: [1, NSNumber(value: n), NSNumber(value: n), 3], dataType: .float32) else { return nil }
        let p = arr.dataPointer.bindMemory(to: Float.self, capacity: n * n * 3)
        for i in 0..<(n * n * 3) { p[i] = 127.0 / 255.0 }
        for y in 0..<outH { for x in 0..<outW {
            // moyenne sur le bloc source correspondant (réduction) ou échantillon (agrandissement)
            let sx0 = Double(s.minX) + Double(x) / scale, sx1 = Double(s.minX) + Double(x + 1) / scale
            let sy0 = Double(s.minY) + Double(y) / scale, sy1 = Double(s.minY) + Double(y + 1) / scale
            let x0 = Int(sx0), x1 = max(x0, min(s.width - 1, Int(sx1.rounded(.up)) - 1))
            let y0 = Int(sy0), y1 = max(y0, min(s.height - 1, Int(sy1.rounded(.up)) - 1))
            var r = 0, g = 0, b = 0, c = 0, tot = 0
            for yy in y0...y1 { for xx in x0...x1 where xx < s.width && yy < s.height {
                tot += 1
                if s.mask[yy * s.width + xx] { let q = (yy * s.width + xx) * 4; r += Int(s.rgba[q]); g += Int(s.rgba[q + 1]); b += Int(s.rgba[q + 2]); c += 1 }
            } }
            guard tot > 0, c * 2 >= tot else { continue }
            let o = ((oy + y) * n + ox + x) * 3
            p[o] = Float(r / c) / 255; p[o + 1] = Float(g / c) / 255; p[o + 2] = Float(b / c) / 255
        } }
        return arr
    }

    static func floats(_ a: MLMultiArray) -> [Float] {
        let n = a.count
        var out = [Float](repeating: 0, count: n)
        switch a.dataType {
        case .float32: let p = a.dataPointer.bindMemory(to: Float.self, capacity: n); for i in 0..<n { out[i] = p[i] }
        case .float16: let p = a.dataPointer.bindMemory(to: Float16.self, capacity: n); for i in 0..<n { out[i] = Float(p[i]) }
        default: let p = a.dataPointer.bindMemory(to: Double.self, capacity: n); for i in 0..<n { out[i] = Float(p[i]) }
        }
        return out
    }

    /// Plans de caractéristiques (3 × 40 × 64 × 64) décrivant la forme.
    public func triplane(for s: Silhouette) throws -> MLMultiArray {
        guard let img = Self.prepareImage(s) else { throw NeuralError.noObject }
        let out = try encoder.prediction(from: MLDictionaryFeatureProvider(dictionary: ["image": MLFeatureValue(multiArray: img)]))
        guard let t = out.featureValue(for: "triplane")?.multiArrayValue else { throw NeuralError.badOutput }
        // le décodeur attend du float32
        let src = Self.floats(t)
        let dst = try MLMultiArray(shape: [3, 40, 64, 64], dataType: .float32)
        let q = dst.dataPointer.bindMemory(to: Float.self, capacity: src.count)
        for i in 0..<src.count { q[i] = src[i] }
        return dst
    }

    /// Interroge le réseau en des points (x = profondeur avant, y = droite, z = haut, repère de grille −1…1).
    /// Retourne densité brute et couleur (0…1) par point.
    public func query(triplane: MLMultiArray, points: [SIMD3<Float>]) throws -> (density: [Float], color: [SIMD3<Float>]) {
        var dens = [Float](), cols = [SIMD3<Float>]()
        dens.reserveCapacity(points.count); cols.reserveCapacity(points.count)
        let N = Self.chunk
        let pa = try MLMultiArray(shape: [NSNumber(value: N), 3], dataType: .float32)
        let pp = pa.dataPointer.bindMemory(to: Float.self, capacity: N * 3)
        var i = 0
        while i < points.count {
            let m = min(N, points.count - i)
            for k in 0..<N { let p = k < m ? points[i + k] : .zero; pp[k * 3] = p.x; pp[k * 3 + 1] = p.y; pp[k * 3 + 2] = p.z }
            let out = try decoder.prediction(from: MLDictionaryFeatureProvider(dictionary: [
                "triplane": MLFeatureValue(multiArray: triplane), "points": MLFeatureValue(multiArray: pa)]))
            guard let d = out.featureValue(for: "density")?.multiArrayValue, let f = out.featureValue(for: "features")?.multiArrayValue
            else { throw NeuralError.badOutput }
            let df = Self.floats(d), ff = Self.floats(f)
            for k in 0..<m {
                dens.append(df[k])
                func sig(_ v: Float) -> Float { 1 / (1 + exp(-v)) }
                cols.append(SIMD3(sig(ff[k * 3]), sig(ff[k * 3 + 1]), sig(ff[k * 3 + 2])))
            }
            i += m
        }
        return (dens, cols)
    }

    /// Seuil de densité brute (équivalent à 25 sur la densité du modèle d'origine : ln 25 + 1).
    static let densityThreshold: Float = 4.2189

    /// Volume de cases 8×8×3,2 mm : hauteur totale `heightMM`, face = +Z du volume, droite de la photo = +X.
    public func voxels(from front: Silhouette, heightMM: Double, cellXZ: Double, cellY: Double,
                       maxCells: Int, progress: ((Double) -> Void)? = nil) throws -> (VoxelModel, SIMD3<Float>?) {
        let tri = try triplane(for: front)
        progress?(0.5)
        // 1) passe grossière : boîte englobante de l'objet dans le repère de grille
        let R = 64
        var pts = [SIMD3<Float>](); pts.reserveCapacity(R * R * R)
        for a in 0..<R { for b in 0..<R { for c in 0..<R {
            let f = { (i: Int) in Float(i) / Float(R - 1) * 2 - 1 }
            pts.append(SIMD3(f(a), f(b), f(c)))
        } } }
        let coarse = try query(triplane: tri, points: pts).density
        var lo = SIMD3<Int>(R, R, R), hi = SIMD3<Int>(-1, -1, -1)
        var idx = 0
        for a in 0..<R { for b in 0..<R { for c in 0..<R {
            if coarse[idx] > Self.densityThreshold {
                lo = SIMD3(min(lo.x, a), min(lo.y, b), min(lo.z, c)); hi = SIMD3(max(hi.x, a), max(hi.y, b), max(hi.z, c))
            }
            idx += 1
        } } }
        guard hi.x >= 0 else { throw NeuralError.noObject }
        let unit = 2.0 / Double(R - 1)                    // taille d'une case grossière, en unités de grille
        let zLo = Double(lo.z) * unit - 1 - unit / 2, zHi = Double(hi.z) * unit - 1 + unit / 2
        let cx = (Double(lo.x) + Double(hi.x)) / 2 * unit - 1, cy = (Double(lo.y) + Double(hi.y)) / 2 * unit - 1
        let heightUnits = zHi - zLo
        let widthUnits = Double(hi.y - lo.y + 1) * unit, depthUnits = Double(hi.x - lo.x + 1) * unit
        let mmPerUnit = heightMM / heightUnits
        var nx = max(1, Int((widthUnits * mmPerUnit / cellXZ).rounded(.up))) + 2
        var nz = max(1, Int((depthUnits * mmPerUnit / cellXZ).rounded(.up))) + 2
        let nl = max(3, Int((heightMM / cellY).rounded()))
        while nx * nz * nl > maxCells && nx > 4 { nx -= 1; nz = max(1, nz - 1) }
        // 2) interrogation précise aux centres des cases
        var model = VoxelModel(nx: nx, nz: nz, nl: nl)
        // Sur-échantillonnage 2×2×2 : une partie fine (éventail, ailes) plus mince qu'une case doit rester visible.
        var cells = [SIMD3<Float>](); cells.reserveCapacity(nx * nz * nl * 8)
        let offs: [Double] = [-0.25, 0.25]
        for l in 0..<nl { for iz in 0..<nz { for ix in 0..<nx {
            for oz in offs { for ox in offs { for oy in offs {
                let X = (Double(ix) + 0.5 + ox - Double(nx) / 2) * cellXZ
                let Z = (Double(iz) + 0.5 + oz - Double(nz) / 2) * cellXZ
                let Y = (Double(l) + 0.5 + oy) * cellY
                cells.append(SIMD3(Float(cx + Z / mmPerUnit), Float(cy + X / mmPerUnit), Float(zLo + Y / mmPerUnit)))
            } } }
        } } }
        progress?(0.65)
        let r = try query(triplane: tri, points: cells)
        for i in 0..<(nx * nz * nl) {
            var hits = 0; var acc = SIMD3<Float>(0, 0, 0)
            for k in 0..<8 where r.density[i * 8 + k] > Self.densityThreshold { hits += 1; acc += r.color[i * 8 + k] }
            guard hits >= 1 else { continue }
            model.filled[i] = true
            let c = acc / Float(hits)
            model.rgb[i] = RGB8(r: UInt8(max(0, min(255, c.x * 255))), g: UInt8(max(0, min(255, c.y * 255))), b: UInt8(max(0, min(255, c.z * 255))))
        }
        progress?(0.9)
        return (model, nil)
    }
}
