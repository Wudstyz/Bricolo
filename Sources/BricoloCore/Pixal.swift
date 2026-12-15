import Foundation
import ImageIO
import UniformTypeIdentifiers

public enum PixalError: Error { case notInstalled, failed(String), noObject, cancelled }

/// Reconstruction 3D par apprentissage avec Pixal3D (TencentARC, MIT), via pixal3d.cpp (GGML + Metal) :
/// un réseau devine la forme complète depuis 1 photo (modèle « une vue ») ou 4 photos (modèle « 4 vues »).
/// Il comprend qu'un éventail est fin, qu'une tête est ronde. Tout reste local et hors-ligne une fois les poids installés.
public enum PixalInstall {
    public struct File: Sendable { public let name: String; public let bytes: Int64 }
    public enum Pack: String, CaseIterable, Sendable {
        case single = "sv", multi = "mv"
        public var repo: String { self == .single ? "raven38/pixal3d-sv-q8_0-v1" : "raven38/pixal3d-q8_0-v1" }
        public var files: [File] {
            let s = rawValue
            return [File(name: "dinov3.gguf", bytes: 323_657_920), File(name: "pixal3d_naf.gguf", bytes: 1_334_656),
                    File(name: "ss_dec.gguf", bytes: 147_379_392), File(name: "shape_dec.gguf", bytes: 881_361_568),
                    File(name: "pixal3d_ss_flow_\(s).gguf", bytes: 1_426_559_744),
                    File(name: "pixal3d_shape_flow_512_\(s).gguf", bytes: 1_476_761_760),
                    File(name: "pixal3d_shape_flow_1024_\(s).gguf", bytes: 1_476_761_760),
                    File(name: "pixal3d-models.json", bytes: 0), File(name: "MIT_LICENSE.md", bytes: 0),
                    File(name: "DINOV3_LICENSE.md", bytes: 0)]
        }
        public var totalBytes: Int64 { files.reduce(0) { $0 + $1.bytes } }
        public var title: String { self == .single ? L.t("1 photo", "1 photo") : L.t("4 photos", "4 photos") }
    }

    public static var support: URL {
        if let p = ProcessInfo.processInfo.environment["BRICOLO_PIXAL"] { return URL(fileURLWithPath: p) }
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Bricolo/Pixal3D", isDirectory: true)
    }
    public static func modelsDir(_ p: Pack) -> URL { support.appendingPathComponent("Models/\(p.rawValue)", isDirectory: true) }

    /// Programme auxiliaire : dans l'app (Contents/Helpers/pixal3d), sinon dossier de support, sinon build/ du dépôt.
    public static var helper: URL? {
        var cands = [URL]()
        if let r = Bundle.main.resourceURL { cands.append(r.deletingLastPathComponent().appendingPathComponent("Helpers/pixal3d/trellis-cli")) }
        cands.append(support.appendingPathComponent("bin/trellis-cli"))
        cands.append(URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent("build/pixal3d-helper/trellis-cli"))
        return cands.first { FileManager.default.isExecutableFile(atPath: $0.path) }
    }
    public static func isInstalled(_ p: Pack) -> Bool {
        let d = modelsDir(p)
        return p.files.allSatisfy { f in
            var isDir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: d.appendingPathComponent(f.name).path, isDirectory: &isDir) else { return false }
            guard f.bytes > 0 else { return true }
            let size = (try? FileManager.default.attributesOfItem(atPath: d.appendingPathComponent(f.name).path)[.size] as? Int64) ?? 0
            return size == f.bytes
        }
    }
    /// Utilisable pour ce nombre de photos : le modèle 4 vues pour 4 photos, sinon le modèle une vue.
    public static func pack(forViews n: Int) -> Pack { n >= 4 ? .multi : .single }
    public static func isReady(forViews n: Int) -> Bool { helper != nil && isInstalled(pack(forViews: n)) }

    /// Télécharge un jeu de poids depuis Hugging Face (dépôts publics). Reprend les fichiers déjà complets.
    public static func download(_ p: Pack, progress: @escaping @Sendable (Double, String) -> Void) async throws {
        let dir = modelsDir(p)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let total = Double(max(1, p.totalBytes)); var done = 0.0
        for f in p.files {
            let dest = dir.appendingPathComponent(f.name)
            if let sz = (try? FileManager.default.attributesOfItem(atPath: dest.path)[.size] as? Int64), f.bytes == 0 ? sz > 0 : sz == f.bytes {
                done += Double(f.bytes); progress(done / total, f.name); continue
            }
            // Fichier identique dans l'autre jeu : lien plutôt que second téléchargement.
            let other = modelsDir(p == .single ? .multi : .single).appendingPathComponent(f.name)
            if !f.name.contains("_sv") && !f.name.contains("_mv") && f.name != "pixal3d-models.json",
               FileManager.default.fileExists(atPath: other.path), (try? FileManager.default.attributesOfItem(atPath: other.path)[.size] as? Int64) == f.bytes {
                try? FileManager.default.removeItem(at: dest)
                try FileManager.default.linkItem(at: other, to: dest)
                done += Double(f.bytes); progress(done / total, f.name); continue
            }
            let url = URL(string: "https://huggingface.co/\(p.repo)/resolve/main/\(f.name)")!
            let base = done
            let tmp = try await Downloader.fetch(url) { frac in progress((base + frac * Double(f.bytes)) / total, f.name) }
            try? FileManager.default.removeItem(at: dest)
            try FileManager.default.moveItem(at: tmp, to: dest)
            done += Double(f.bytes); progress(done / total, f.name)
        }
    }
}

private final class Downloader: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    var onProgress: (Double) -> Void = { _ in }
    var cont: CheckedContinuation<URL, Error>?
    static func fetch(_ url: URL, progress: @escaping (Double) -> Void) async throws -> URL {
        let d = Downloader(); d.onProgress = progress
        let s = URLSession(configuration: .default, delegate: d, delegateQueue: nil)
        defer { s.finishTasksAndInvalidate() }
        return try await withCheckedThrowingContinuation { c in d.cont = c; s.downloadTask(with: url).resume() }
    }
    func urlSession(_ s: URLSession, downloadTask: URLSessionDownloadTask, didWriteData _: Int64, totalBytesWritten w: Int64, totalBytesExpectedToWrite e: Int64) {
        if e > 0 { onProgress(Double(w) / Double(e)) }
    }
    func urlSession(_ s: URLSession, downloadTask t: URLSessionDownloadTask, didFinishDownloadingTo loc: URL) {
        if let r = t.response as? HTTPURLResponse, r.statusCode != 200 { cont?.resume(throwing: PixalError.failed("HTTP \(r.statusCode)")); cont = nil; return }
        let keep = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        do { try FileManager.default.moveItem(at: loc, to: keep); cont?.resume(returning: keep) } catch { cont?.resume(throwing: error) }
        cont = nil
    }
    func urlSession(_ s: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error { cont?.resume(throwing: error); cont = nil }
    }
}

/// Occupation du volume devinée par le réseau (grille 512³, repère : x = droite, y = haut, z = face).
public struct PixalOccupancy: Sendable {
    public var res: Int
    public var coords: [Int32]      // x, y, z consécutifs
    public var count: Int { coords.count / 3 }
}

public final class PixalRunner: @unchecked Sendable {
    private var process: Process?
    private let lock = NSLock()
    private var cancelled = false
    public init() {}

    public func cancel() {
        lock.lock(); cancelled = true; let p = process; lock.unlock()
        p?.terminate()
    }

    /// Écrit les photos détourées au cadrage attendu : objet à 85 % du cadre, même échelle pour toutes les vues.
    /// Écrit les vues canoniques. Les photos d'un même objet partagent sa hauteur : chaque vue est donc remise à la même
    /// hauteur (médiane) et centrée, ce qui absorbe les écarts de zoom/cadrage entre photos. Une vue arrière ou gauche
    /// manquante est déduite par symétrie (miroir de la vue avant ou droite).
    static func writeViews(_ views: [PhotoView], to dir: URL, multi: Bool) throws -> [URL] {
        let n = 1024
        func render(_ v: PhotoView, scale: Double) -> [UInt8] {
            let s = v.silhouette
            var px = [UInt8](repeating: 0, count: n * n * 4)
            let ow = max(1, min(n, Int(Double(s.bboxW) * scale))), oh = max(1, min(n, Int(Double(s.bboxH) * scale)))
            let ox = (n - ow) / 2, oy = (n - oh) / 2
            for y in 0..<oh { for x in 0..<ow {
                let sx = min(s.width - 1, s.minX + Int(Double(x) / scale)), sy = min(s.height - 1, s.minY + Int(Double(y) / scale))
                let qx = ox + x, qy = oy + y
                guard qx >= 0, qy >= 0, qx < n, qy < n, s.mask[sy * s.width + sx] else { continue }
                let p = (sy * s.width + sx) * 4, q = (qy * n + qx) * 4
                px[q] = s.rgba[p]; px[q + 1] = s.rgba[p + 1]; px[q + 2] = s.rgba[p + 2]; px[q + 3] = 255
            } }
            return px
        }
        func mirrored(_ px: [UInt8]) -> [UInt8] {
            var out = px
            for y in 0..<n { for x in 0..<n { let a = (y * n + x) * 4, b = (y * n + (n - 1 - x)) * 4
                out[a] = px[b]; out[a + 1] = px[b + 1]; out[a + 2] = px[b + 2]; out[a + 3] = px[b + 3] } }
            return out
        }
        if !multi {
            guard let v = views.first(where: { $0.angle == 0 }) ?? views.first else { throw PixalError.noObject }
            let url = dir.appendingPathComponent("front.png")
            try writePNG(render(v, scale: 1024.0 * 0.85 / Double(max(v.silhouette.bboxH, v.silhouette.bboxW))), size: n, to: url)
            return [url]
        }
        let byAngle = Dictionary(views.map { ($0.angle, $0) }, uniquingKeysWith: { a, _ in a })
        guard byAngle[0] != nil, byAngle[90] != nil || byAngle[270] != nil else { throw PixalError.failed("4 vues requises") }
        let heights = byAngle.values.map { Double($0.silhouette.bboxH) }.sorted()
        let h = heights[heights.count / 2]
        var maxW = 1.0
        for v in byAngle.values { maxW = max(maxW, Double(v.silhouette.bboxW) * (h > 0 ? 1 : 1)) }
        var imgs = [Int: [UInt8]]()
        for (a, v) in byAngle {
            let hv = Double(v.silhouette.bboxH)
            // même hauteur pour toutes les vues, sans dépasser le cadre en largeur
            let sc = min(1024.0 * 0.85 / h, 1024.0 * 0.95 / Double(max(1, v.silhouette.bboxW)))
            _ = hv
            imgs[a] = render(v, scale: sc)
        }
        if imgs[90] == nil, let l = imgs[270] { imgs[90] = mirrored(l) }
        if imgs[270] == nil, let r = imgs[90] { imgs[270] = mirrored(r) }
        if imgs[180] == nil, let f = imgs[0] { imgs[180] = mirrored(f) }
        var urls = [URL]()
        for (i, a) in [0, 90, 180, 270].enumerated() {
            guard let px = imgs[a] else { throw PixalError.failed("4 vues requises") }
            let url = dir.appendingPathComponent("view\(i).png")
            try writePNG(px, size: n, to: url)
            urls.append(url)
        }
        return urls
    }

    static func writePNG(_ px: [UInt8], size n: Int, to url: URL) throws {
        var data = px
        let img: CGImage? = data.withUnsafeMutableBytes { raw in
            guard let ctx = CGContext(data: raw.baseAddress, width: n, height: n, bitsPerComponent: 8, bytesPerRow: n * 4,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
            return ctx.makeImage()
        }
        guard let img, let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else { throw PixalError.failed("PNG") }
        CGImageDestinationAddImage(dest, img, nil)
        guard CGImageDestinationFinalize(dest) else { throw PixalError.failed("PNG") }
    }

    /// Lance le moteur et retourne l'occupation. `progress` reçoit (0…1, message).
    public func occupancy(for views: [PhotoView], seed: Int = 42, progress: @escaping @Sendable (Double, String) -> Void) throws -> PixalOccupancy {
        // Banc d'essai : occupation déjà calculée (BRICOLO_COORDS=fichier) pour itérer sur les couleurs sans relancer le réseau.
        if let c = ProcessInfo.processInfo.environment["BRICOLO_COORDS"], let d = try? Data(contentsOf: URL(fileURLWithPath: c)), d.count > 8 {
            let ints: [Int32] = d.withUnsafeBytes { Array($0.bindMemory(to: Int32.self)) }
            let n = Int(ints[0]); return PixalOccupancy(res: Int(ints[1]), coords: Array(ints[2..<(2 + n * 3)]))
        }
        let angles = Set(views.map { $0.angle })
        let multi = angles.isSuperset(of: [0, 90, 180, 270])
        let pack: PixalInstall.Pack = multi ? .multi : .single
        guard let helper = PixalInstall.helper, PixalInstall.isInstalled(pack) else { throw PixalError.notInstalled }
        let work = FileManager.default.temporaryDirectory.appendingPathComponent("bricolo-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: work) }
        let imgs = try Self.writeViews(views, to: work, multi: multi)
        let out = work.appendingPathComponent("coords.bin")
        var args = ["--models", PixalInstall.modelsDir(pack).path, "--res", "1024", "--no-texture", "--seed", String(seed)]
        if multi { args += ["--views", work.path, "--mesh-scale", "1.0"] }
        else { args += ["--sv-image", imgs[0].path, "--pixal3d-weights", "sv"] }
        args += [work.appendingPathComponent("out.glb").path]

        let p = Process()
        p.executableURL = helper
        p.arguments = args
        var env = ProcessInfo.processInfo.environment; env["TRELLIS_DUMP_COORDS"] = out.path
        p.environment = env
        let pipe = Pipe(); p.standardOutput = pipe; p.standardError = pipe
        lock.lock(); process = p; let wasCancelled = cancelled; lock.unlock()
        if wasCancelled { throw PixalError.cancelled }
        try p.run()
        progress(0.02, L.t("Le réseau prépare les photos", "The network is preparing the photos"))
        var tail = [String]()
        let h = pipe.fileHandleForReading
        var buf = Data()
        while true {
            let chunk = h.availableData
            if chunk.isEmpty { break }
            buf.append(chunk)
            while let nl = buf.firstIndex(where: { $0 == 10 || $0 == 13 }) {
                let line = String(decoding: buf[buf.startIndex..<nl], as: UTF8.self); buf.removeSubrange(buf.startIndex...nl)
                if line.isEmpty { continue }
                tail.append(line); if tail.count > 12 { tail.removeFirst() }
                if let (f, m) = Self.parseProgress(line, multi: multi) { progress(f, m) }
            }
        }
        p.waitUntilExit()
        lock.lock(); let c = cancelled; process = nil; lock.unlock()
        if c { throw PixalError.cancelled }
        guard p.terminationStatus == 0, let d = try? Data(contentsOf: out), d.count > 8 else {
            throw PixalError.failed(tail.suffix(4).joined(separator: " | "))
        }
        if let keep = ProcessInfo.processInfo.environment["BRICOLO_SAVE_COORDS"] { try? d.write(to: URL(fileURLWithPath: keep)) }
        let ints: [Int32] = d.withUnsafeBytes { Array($0.bindMemory(to: Int32.self)) }
        let n = Int(ints[0]), res = Int(ints[1])
        guard n > 0, ints.count >= 2 + n * 3 else { throw PixalError.noObject }
        return PixalOccupancy(res: res, coords: Array(ints[2..<(2 + n * 3)]))
    }

    /// Progression approximative : conditionnement, flux de structure (le plus long), flux de forme.
    static func parseProgress(_ line: String, multi: Bool) -> (Double, String)? {
        if line.contains("[2/6]") || line.contains("DINOv3 conditioning") { return (0.04, L.t("Analyse des photos", "Analysing the photos")) }
        if line.contains("[3/6]") || line.contains("[2/6] SS") { return (0.08, L.t("Le réseau devine la structure", "The network is inferring the structure")) }
        if line.contains("shape SLAT") || line.contains("[3/6] shape") { return (0.7, L.t("Le réseau affine la forme", "The network is refining the shape")) }
        if let r = line.range(of: #"(\d+)/(\d+)\s"#, options: .regularExpression), line.contains("[flow]") {
            let parts = line[r].split(separator: "/").compactMap { Int($0.trimmingCharacters(in: .whitespaces)) }
            if parts.count == 2, parts[1] > 0 {
                let f = Double(parts[0]) / Double(parts[1])
                return (line.contains("shape") ? 0.7 + 0.25 * f : 0.08 + 0.6 * f, L.t("Le réseau calcule la forme", "The network is computing the shape"))
            }
        }
        return nil
    }
}

extension Reconstructor {
    /// Recouvrement (0…1) entre la silhouette de la photo et celle du volume vu sous le même angle.
    static func silhouetteAgreement(_ m: VoxelModel, _ v: ViewInfo) -> Double {
        let nx = m.nx, nz = m.nz, nl = m.nl
        let offX = Double(nx) / 2, offZ = Double(nz) / 2
        var proj = 0, inter = 0
        // projection : pour chaque rangée et chaque position horizontale de la vue, y a-t-il une case pleine sur la ligne de visée ?
        var seenCol = Set<Int>()
        for l in 0..<nl {
            seenCol.removeAll(keepingCapacity: true)
            let Y = (Double(l) + 0.5) * cellY
            for iz in 0..<nz { for ix in 0..<nx where m.filled[m.idx(ix, iz, l)] {
                let X = (Double(ix) + 0.5 - offX) * cellXZ, Z = (Double(iz) + 0.5 - offZ) * cellXZ
                let u = X * v.cosT - Z * v.sinT
                seenCol.insert(Int((u / cellXZ).rounded(.down)))
            } }
            for k in seenCol {
                proj += 1
                let u = (Double(k) + 0.5) * cellXZ
                let px = Int(v.cx + u / v.mmPerPx), py = Int(v.bottom - Y / v.mmPerPx)
                if px >= 0, py >= 0, px < v.sil.width, py < v.sil.height, v.sil.mask[py * v.sil.width + px] { inter += 1 }
            }
        }
        // surface de la photo exprimée en cases
        var photo = 0
        let w = v.sil.width
        for y in v.sil.minY...v.sil.maxY { for x in v.sil.minX...v.sil.maxX where v.sil.mask[y * w + x] { photo += 1 } }
        let photoCells = Double(photo) * v.mmPerPx * v.mmPerPx / (cellXZ * cellY)
        let union = Double(proj) + photoCells - Double(inter)
        return union > 0 ? Double(inter) / union : 0
    }

    /// Une seule photo : le dos n'est pas connu. Plutôt que de recopier la face (visage, boutons) à l'arrière, chaque case
    /// non vue prend la couleur dominante « hors peau » de sa rangée (cheveux sur la tête, vêtement sur le corps,
    /// pantalon sur les jambes), lissée sur quelques rangées. Peau seulement si la rangée n'a rien d'autre (mains, pieds nus).
    /// Les dessins ont des traits de contour noirs de quelques pixels : lus tels quels, ils donnent des carrés noirs au milieu
    /// d'une zone de couleur. On repère les pixels sombres qui font partie d'un trait fin (ils disparaissent à l'ouverture
    /// morphologique du masque sombre ; les grands aplats sombres — cheveux, bottes, yeux — résistent) et on les remplace par
    /// la couleur de leurs voisins. N'agit que sur les couleurs lues : masque et formes ne changent pas.
    static func flattenOutlines(_ s: Silhouette) -> Silhouette {
        let w = s.width, h = s.height
        guard w > 8, h > 8, s.rgba.count >= w * h * 4 else { return s }
        let r = max(2, s.bboxH / 150)
        var dark = [Bool](repeating: false, count: w * h)
        for i in 0..<(w * h) where s.mask[i] {
            let l = 0.299 * Double(s.rgba[i * 4]) + 0.587 * Double(s.rgba[i * 4 + 1]) + 0.114 * Double(s.rgba[i * 4 + 2])
            dark[i] = l < 45
        }
        func erode(_ a: [Bool], _ r: Int) -> [Bool] {
            var t = a
            for y in 0..<h { for x in 0..<w where a[y * w + x] {          // horizontal
                var ok = true
                for dx in -r...r { let X = x + dx; if X < 0 || X >= w || !a[y * w + X] { ok = false; break } }
                t[y * w + x] = ok
            } }
            var o = t
            for y in 0..<h { for x in 0..<w where t[y * w + x] {          // vertical
                var ok = true
                for dy in -r...r { let Y = y + dy; if Y < 0 || Y >= h || !t[Y * w + x] { ok = false; break } }
                o[y * w + x] = ok
            } }
            return o
        }
        func dilate(_ a: [Bool], _ r: Int) -> [Bool] {
            var t = [Bool](repeating: false, count: w * h)
            for y in 0..<h { for x in 0..<w where a[y * w + x] {
                for dx in -r...r { let X = x + dx; if X >= 0 && X < w { t[y * w + X] = true } }
            } }
            var o = [Bool](repeating: false, count: w * h)
            for y in 0..<h { for x in 0..<w where t[y * w + x] {
                for dy in -r...r { let Y = y + dy; if Y >= 0 && Y < h { o[Y * w + x] = true } }
            } }
            return o
        }
        let kept = dilate(erode(dark, r), r)
        var thin = [Bool](repeating: false, count: w * h)
        var count = 0
        for i in 0..<(w * h) where dark[i] && !kept[i] && s.mask[i] { thin[i] = true; count += 1 }
        if count == 0 { return s }
        var out = s
        var pending = thin
        for _ in 0..<(r * 4 + 6) {
            var fill = [(Int, UInt8, UInt8, UInt8)]()
            for y in 0..<h { for x in 0..<w where pending[y * w + x] {
                var rr = 0, gg = 0, bb = 0, n = 0
                for dy in -1...1 { for dx in -1...1 {
                    let X = x + dx, Y = y + dy
                    guard X >= 0, Y >= 0, X < w, Y < h else { continue }
                    let j = Y * w + X
                    if s.mask[j] && !pending[j] {
                        rr += Int(out.rgba[j * 4]); gg += Int(out.rgba[j * 4 + 1]); bb += Int(out.rgba[j * 4 + 2]); n += 1
                    }
                } }
                if n > 0 { fill.append((y * w + x, UInt8(rr / n), UInt8(gg / n), UInt8(bb / n))) }
            } }
            if fill.isEmpty { break }
            for (i, r8, g8, b8) in fill { out.rgba[i * 4] = r8; out.rgba[i * 4 + 1] = g8; out.rgba[i * 4 + 2] = b8; pending[i] = false }
        }
        return out
    }

    /// Version « pixel art » d'une vue, à la résolution des briques (8 mm de large, 6,4 mm de haut = 2 plaques) : chaque bloc prend
    /// UNE couleur, la dominante du bloc (pas la moyenne, qui mélangerait contour et aplat). Les couleurs sont ensuite lues sur
    /// cette image et non sur la photo : plus de pixels parasites, des aplats nets alignés sur la grille des briques.
    static func pixelate(_ s: Silhouette, mmPerPx: Double, cx: Double, bottom: Double) -> Silhouette {
        let w = s.width, h = s.height
        guard w > 8, h > 8, s.rgba.count >= w * h * 4, mmPerPx > 0 else { return s }
        let pw = cellXZ / mmPerPx, ph = 6.4 / mmPerPx
        guard pw >= 2, ph >= 2 else { return s }
        var out = s
        func bx(_ x: Int) -> Int { Int(((Double(x) + 0.5 - (cx - pw / 2)) / pw).rounded(.down)) }
        func by(_ y: Int) -> Int { Int(((bottom - (Double(y) + 0.5)) / ph).rounded(.down)) }
        struct Acc { var n = 0, r = 0, g = 0, b = 0 }
        var blocks = [Int: [Int: Acc]]()        // bloc -> (classe de couleur -> cumul)
        func key(_ i: Int) -> Int { (Int(s.rgba[i * 4]) >> 4) << 8 | (Int(s.rgba[i * 4 + 1]) >> 4) << 4 | (Int(s.rgba[i * 4 + 2]) >> 4) }
        func bid(_ x: Int, _ y: Int) -> Int { (bx(x) + 4096) * 8192 + (by(y) + 4096) }
        for y in 0..<h { for x in 0..<w {
            let i = y * w + x
            guard s.mask[i] else { continue }
            let b = bid(x, y), k = key(i)
            var a = blocks[b, default: [:]][k, default: Acc()]
            a.n += 1; a.r += Int(s.rgba[i * 4]); a.g += Int(s.rgba[i * 4 + 1]); a.b += Int(s.rgba[i * 4 + 2])
            blocks[b, default: [:]][k] = a
        } }
        var pick = [Int: (UInt8, UInt8, UInt8)]()
        for (b, classes) in blocks {
            // classe dominante, en regroupant ses voisines proches pour ne pas scinder un dégradé doux
            var chosen = classes[classes.keys.min()!]!, bestN = -1, bestScore = -1.0
            for (k, a) in classes.sorted(by: { $0.key < $1.key }) {
                var tot = a.n
                for (k2, a2) in classes where k2 != k {
                    let dr = ((k >> 8) & 15) - ((k2 >> 8) & 15), dg = ((k >> 4) & 15) - ((k2 >> 4) & 15), db = (k & 15) - (k2 & 15)
                    if abs(dr) <= 1 && abs(dg) <= 1 && abs(db) <= 1 { tot += a2.n }
                }
                // un contour sombre (bord de silhouette) ne doit pas l'emporter sur l'aplat clair qu'il borde
                let lum = Double(a.r / a.n) * 0.299 + Double(a.g / a.n) * 0.587 + Double(a.b / a.n) * 0.114
                let score = Double(tot) * (lum < 100 ? 0.55 : 1.0)
                if score > bestScore { bestScore = score; bestN = tot; chosen = a }
            }
            pick[b] = (UInt8(chosen.r / chosen.n), UInt8(chosen.g / chosen.n), UInt8(chosen.b / chosen.n))
        }
        for y in 0..<h { for x in 0..<w {
            let i = y * w + x
            guard s.mask[i], let c = pick[bid(x, y)] else { continue }
            out.rgba[i * 4] = c.0; out.rgba[i * 4 + 1] = c.1; out.rgba[i * 4 + 2] = c.2
        } }
        return out
    }

    static func paintBackFromEdges(_ m: inout VoxelModel, seen: inout [Bool]) {
        let nx = m.nx, nz = m.nz, nl = m.nl
        func isSkin(_ c: RGB8) -> Bool { let l = c.lab; return l.l > 50 && l.a > 3 && l.a < 32 && l.b > 10 && l.b < 42 }
        var dom = [RGB8?](repeating: nil, count: nl)
        for l in 0..<nl {
            var bins = [Int: (n: Int, r: Int, g: Int, b: Int)](), skin = (n: 0, r: 0, g: 0, b: 0)
            for z in 0..<nz { for x in 0..<nx {
                let i = (l * nz + z) * nx + x
                guard m.filled[i], seen[i] else { continue }
                let c = m.rgb[i]
                if isSkin(c) { skin.n += 1; skin.r += Int(c.r); skin.g += Int(c.g); skin.b += Int(c.b); continue }
                let key = Int(c.r >> 5) << 6 | Int(c.g >> 5) << 3 | Int(c.b >> 5)
                var e = bins[key] ?? (0, 0, 0, 0); e.n += 1; e.r += Int(c.r); e.g += Int(c.g); e.b += Int(c.b); bins[key] = e
            } }
            if let top = bins.values.max(by: { $0.n != $1.n ? $0.n < $1.n : ($0.r + $0.g * 3 + $0.b * 7) < ($1.r + $1.g * 3 + $1.b * 7) }), top.n >= 3 { dom[l] = RGB8(r: UInt8(top.r / top.n), g: UInt8(top.g / top.n), b: UInt8(top.b / top.n)) }
            else if skin.n > 0 { dom[l] = RGB8(r: UInt8(skin.r / skin.n), g: UInt8(skin.g / skin.n), b: UInt8(skin.b / skin.n)) }
        }
        func med(_ v: [UInt8]) -> UInt8 { v.sorted()[v.count / 2] }
        for l in 0..<nl {
            var rs = [UInt8](), gs = [UInt8](), bs = [UInt8]()
            for k in max(0, l - 3)...min(nl - 1, l + 3) { if let c = dom[k] { rs.append(c.r); gs.append(c.g); bs.append(c.b) } }
            guard !rs.isEmpty else { continue }
            let col = RGB8(r: med(rs), g: med(gs), b: med(bs))
            for z in 0..<nz { for x in 0..<nx {
                let i = (l * nz + z) * nx + x
                if m.filled[i] && !seen[i] { m.rgb[i] = col }
            } }
        }
        seen = zip(m.filled, seen).map { $0 || $1 }
    }

    /// Volume 8 × 8 × 3,2 mm depuis l'occupation du réseau : une case est pleine si assez de voxels fins la touchent,
    /// ou si elle est enfermée par la peau (le réseau ne décrit que la surface).
    static func voxels(from occ: PixalOccupancy, heightMM: Double, maxCells: Int) throws -> VoxelModel {
        let n = occ.count
        guard n > 0 else { throw PixalError.noObject }
        var lo = SIMD3<Int32>(Int32.max, Int32.max, Int32.max), hi = SIMD3<Int32>(Int32.min, Int32.min, Int32.min)
        for i in 0..<n {
            let p = SIMD3(occ.coords[i * 3], occ.coords[i * 3 + 1], occ.coords[i * 3 + 2])
            lo = SIMD3(min(lo.x, p.x), min(lo.y, p.y), min(lo.z, p.z)); hi = SIMD3(max(hi.x, p.x), max(hi.y, p.y), max(hi.z, p.z))
        }
        let unit = heightMM / Double(hi.y - lo.y + 1)               // mm par voxel fin
        let widthMM = Double(hi.x - lo.x + 1) * unit, depthMM = Double(hi.z - lo.z + 1) * unit
        var nx = max(1, Int((widthMM / cellXZ).rounded(.up))) + 1
        var nz = max(1, Int((depthMM / cellXZ).rounded(.up))) + 1
        let nl = max(3, Int((heightMM / cellY).rounded(.up)))
        while nx * nz * nl > maxCells && nx > 4 { nx -= 1; nz = max(1, nz - 1) }
        let cx = Double(lo.x + hi.x + 1) / 2, cz = Double(lo.z + hi.z + 1) / 2
        var count = [Int32](repeating: 0, count: nx * nz * nl)
        var sumX = [Float](repeating: 0, count: nx * nz * nl), sumY = sumX, sumZ = sumX     // position moyenne des voxels fins dans la case, en mm
        for i in 0..<n {
            let X = (Double(occ.coords[i * 3]) + 0.5 - cx) * unit, Z = (Double(occ.coords[i * 3 + 2]) + 0.5 - cz) * unit
            let Y = (Double(occ.coords[i * 3 + 1]) + 0.5 - Double(lo.y)) * unit
            let ix = Int((X / cellXZ + Double(nx) / 2).rounded(.down)), iz = Int((Z / cellXZ + Double(nz) / 2).rounded(.down)), l = Int((Y / cellY).rounded(.down))
            guard ix >= 0, iz >= 0, l >= 0, ix < nx, iz < nz, l < nl else { continue }
            let ci = (l * nz + iz) * nx + ix
            count[ci] += 1
            sumX[ci] += Float(X - (Double(ix) - Double(nx) / 2) * cellXZ); sumZ[ci] += Float(Z - (Double(iz) - Double(nz) / 2) * cellXZ)
            sumY[ci] += Float(Y - Double(l) * cellY)
        }
        let blockVol = (cellXZ / unit) * (cellXZ / unit) * (cellY / unit)
        let threshold = Int32(max(1, blockVol * (Double(ProcessInfo.processInfo.environment["BRICOLO_FILL"] ?? "") ?? 0.04)))
        // Dehors : on inonde depuis l'extérieur à travers les cases sans voxel ; ce qui reste est enfermé donc plein.
        // Fermeture d'une case (dilatation puis érosion) : les petits trous de la peau du réseau sont rebouchés, sinon l'inondation
        // entre par eux et laisse le corps vide, ouvert sur l'intérieur.
        var wall = count.map { $0 > 0 }
        func morph(_ src: [Bool], grow: Bool) -> [Bool] {
            var o = src
            for l in 0..<nl { for z in 0..<nz { for x in 0..<nx {
                let i = (l * nz + z) * nx + x
                var any = false, all = true
                for (dx, dz, dl) in [(1, 0, 0), (-1, 0, 0), (0, 1, 0), (0, -1, 0), (0, 0, 1), (0, 0, -1)] {
                    let X = x + dx, Z = z + dz, L = l + dl
                    let v = X >= 0 && Z >= 0 && L >= 0 && X < nx && Z < nz && L < nl ? src[(L * nz + Z) * nx + X] : !grow
                    if v { any = true } else { all = false }
                }
                o[i] = grow ? (src[i] || any) : (src[i] && all)
            } } }
            return o
        }
        wall = morph(morph(wall, grow: true), grow: false)
        var outside = [Bool](repeating: false, count: nx * nz * nl)
        var stack = [Int]()
        func seed(_ i: Int) { if !wall[i] && !outside[i] { outside[i] = true; stack.append(i) } }
        for l in 0..<nl { for z in 0..<nz { for x in 0..<nx where l == 0 || l == nl - 1 || z == 0 || z == nz - 1 || x == 0 || x == nx - 1 { seed((l * nz + z) * nx + x) } } }
        while let i = stack.popLast() {
            let x = i % nx, z = (i / nx) % nz, l = i / (nx * nz)
            if x > 0 { seed(i - 1) }; if x < nx - 1 { seed(i + 1) }
            if z > 0 { seed(i - nx) }; if z < nz - 1 { seed(i + nx) }
            if l > 0 { seed(i - nx * nz) }; if l < nl - 1 { seed(i + nx * nz) }
        }
        var model = VoxelModel(nx: nx, nz: nz, nl: nl)
        for i in 0..<count.count where count[i] >= threshold || (count[i] == 0 && !outside[i]) { model.filled[i] = true }   // une case de peau trop mince reste vide ; fermée ou enclose, elle est pleine
        // Filaments : une colonne d'une case de large (au plus une voisine sur le même niveau) est un artefact du réseau (mèche,
        // tige parasite) qui ne tiendrait pas en briques. Colonne libre : retirée ; colonne collée à une paroi : retirée si elle
        // dépasse 4 couches (les bords d'une aile ou d'une dérive fines sont inclinés, donc plus courts, et restent).
        for _ in 0..<(ProcessInfo.processInfo.environment["BRICOLO_NOFIL"] != nil ? 0 : 2) {
            var thin = [Bool](repeating: false, count: model.filled.count)
            var free = [Bool](repeating: false, count: model.filled.count)
            for l in 0..<nl { for z in 0..<nz { for x in 0..<nx {
                let i = (l * nz + z) * nx + x
                guard model.filled[i] else { continue }
                var h = 0
                if x > 0, model.filled[i - 1] { h += 1 }
                if x < nx - 1, model.filled[i + 1] { h += 1 }
                if z > 0, model.filled[i - nx] { h += 1 }
                if z < nz - 1, model.filled[i + nx] { h += 1 }
                if h <= 1 { thin[i] = true }
                if h == 0 { free[i] = true }
            } } }
            var drop = [Int]()
            for z in 0..<nz { for x in 0..<nx {
                var l = 0
                while l < nl {
                    let i = (l * nz + z) * nx + x
                    guard thin[i] else { l += 1; continue }
                    var e = l
                    while e + 1 < nl, thin[((e + 1) * nz + z) * nx + x] { e += 1 }
                    for k in l...e { let j = (k * nz + z) * nx + x; if free[j] || e - l + 1 >= 4 { drop.append(j) } }
                    l = e + 1
                }
            } }
            if drop.isEmpty { break }
            for i in drop { model.filled[i] = false }
        }
        model.tmask = targetMasks(model, count: count, sumX: sumX, sumY: sumY, sumZ: sumZ)
        // Peau brute du réseau, regroupée par blocs de 4 voxels fins : sert à montrer ce que l'ordinateur a détecté, avant les briques.
        var seenBlock = Set<Int64>(), shell = [Float]()
        for i in 0..<n {
            let bx = Int64(occ.coords[i * 3] / 4), by = Int64(occ.coords[i * 3 + 1] / 4), bz = Int64(occ.coords[i * 3 + 2] / 4)
            let key = (bx << 42) ^ (by << 21) ^ bz
            if !seenBlock.insert(key).inserted { continue }
            let X = (Double(bx * 4) + 2 - cx) * unit, Z = (Double(bz * 4) + 2 - cz) * unit, Y = (Double(by * 4) + 2 - Double(lo.y)) * unit
            shell += [Float(X / cellXZ + Double(nx) / 2), Float(Y / cellY), Float(Z / cellXZ + Double(nz) / 2)]
        }
        model.shell = shell
        model.shellBlockMM = Float(4 * unit)
        return model
    }

    /// Forme fine à reproduire : dans chaque case traversée par la peau, le plan de la surface (passant par le barycentre des
    /// voxels fins, orienté vers les cases pleines voisines) partage la case en matière et vide, sous-case par sous-case.
    static func targetMasks(_ m: VoxelModel, count: [Int32], sumX: [Float], sumY: [Float], sumZ: [Float]) -> [UInt32] {
        let nx = m.nx, nz = m.nz, nl = m.nl
        var out = [UInt32](repeating: 0, count: nx * nz * nl)
        // positions des 32 sous-cases dans la case (mm) : bit (sy × 4 + sz) × 4 + sx, sy = 0 en haut
        var sub = [(Float, Float, Float)](); sub.reserveCapacity(32)
        for sy in 0..<2 { for sz in 0..<4 { for sx in 0..<4 {
            sub.append((Float(cellXZ) * (Float(sx) + 0.5) / 4, Float(cellY) * (1 - (Float(sy) + 0.5) / 2), Float(cellXZ) * (Float(sz) + 0.5) / 4))
        } } }
        let dirs: [(Int, Int, Int, Float, Float, Float)] = {
            var a = [(Int, Int, Int, Float, Float, Float)]()
            for dl in -1...1 { for dz in -1...1 { for dx in -1...1 where !(dx == 0 && dz == 0 && dl == 0) {
                let v = (Float(dx) * Float(cellXZ), Float(dl) * Float(cellY), Float(dz) * Float(cellXZ))
                let len = (v.0 * v.0 + v.1 * v.1 + v.2 * v.2).squareRoot()
                a.append((dx, dz, dl, v.0 / len, v.1 / len, v.2 / len))
            } } }
            return a
        }()
        for l in 0..<nl { for z in 0..<nz { for x in 0..<nx {
            let i = (l * nz + z) * nx + x
            guard count[i] > 0 else { out[i] = m.filled[i] ? 0xFFFF_FFFF : 0; continue }
            var gx: Float = 0, gy: Float = 0, gz: Float = 0
            for (dx, dz, dl, ux, uy, uz) in dirs {
                let X = x + dx, Z = z + dz, L = l + dl
                let f = X >= 0 && Z >= 0 && L >= 0 && X < nx && Z < nz && L < nl && m.filled[(L * nz + Z) * nx + X]
                let sgn: Float = f ? 1 : -1
                gx += sgn * ux; gy += sgn * uy; gz += sgn * uz
            }
            let len = (gx * gx + gy * gy + gz * gz).squareRoot()
            if len < 0.5 { out[i] = m.filled[i] ? 0xFFFF_FFFF : 0; continue }
            gx /= len; gy /= len; gz /= len
            let c = Float(count[i])
            let sx = sumX[i] / c, sy = sumY[i] / c, sz = sumZ[i] / c
            var mask: UInt32 = 0
            for (k, p) in sub.enumerated() where gx * (p.0 - sx) + gy * (p.1 - sy) + gz * (p.2 - sz) >= 0 { mask |= 1 << UInt32(k) }
            out[i] = mask
        } } }
        return out
    }

    /// Reconstruction par réseau : le volume vient du réseau, les photos ne servent qu'aux couleurs.
    public static func reconstructPixal(views: [PhotoView], settings: ReconstructionSettings, runner: PixalRunner,
                                        progress: @escaping @Sendable (Double, String) -> Void,
                                        warn: (@Sendable (String) -> Void)? = nil) throws -> VoxelModel {
        guard !views.isEmpty else { throw ReconstructionError.noViews }
        let front = views.first { $0.angle == 0 } ?? views[0]
        let ref = front.silhouette
        let refW = Double(ref.bboxW), refH = Double(ref.bboxH)
        let heightMM: Double
        switch settings.scale {
        case .heightCM(let cm): heightMM = cm * 10
        case .widthCM(let cm): heightMM = cm * 10 * refH / refW
        case .studsWide(let n): heightMM = Double(n) * cellXZ * refH / refW
        }
        let occ = try runner.occupancy(for: views, progress: progress)
        progress(0.97, L.t("Construction des briques", "Building the bricks"))
        var infos = [ViewInfo]()
        func info(_ v: PhotoView) -> ViewInfo {
            let s = v.silhouette, th = Double(v.angle) * .pi / 180
            let mm = heightMM / Double(s.bboxH), cxv = Double(s.minX + s.maxX + 1) / 2, bot = Double(s.maxY + 1)
            // 1) on gomme les traits de contour ; 2) on passe la vue en pixel art à la résolution des briques ; 3) les couleurs
            // sont lues sur ce pixel art. La forme, elle, vient du réseau sur les vraies images.
            let clean = pixelate(flattenOutlines(s), mmPerPx: mm, cx: cxv, bottom: bot)
            return ViewInfo(sil: clean, cosT: cos(th), sinT: sin(th), mmPerPx: mm,
                            cx: cxv, bottom: bot, sat: integral(clean), dist: nil)
        }
        let allInfos = views.map { info($0) }
        // Orientation du volume : le réseau peut livrer la forme tournée d'un demi-tour ou en miroir par rapport aux photos
        // (la face du volume regarde alors du côté du dos : le visage serait peint à l'arrière). On essaie les quatre
        // orientations et on garde celle dont les silhouettes concordent le mieux avec TOUTES les photos.
        var lo3 = SIMD3<Int32>(Int32.max, Int32.max, Int32.max), hi3 = SIMD3<Int32>(Int32.min, Int32.min, Int32.min)
        for i in 0..<occ.count {
            let p = SIMD3(occ.coords[i * 3], occ.coords[i * 3 + 1], occ.coords[i * 3 + 2])
            lo3 = SIMD3(min(lo3.x, p.x), min(lo3.y, p.y), min(lo3.z, p.z)); hi3 = SIMD3(max(hi3.x, p.x), max(hi3.y, p.y), max(hi3.z, p.z))
        }
        func oriented(_ flipX: Bool, _ flipZ: Bool) -> PixalOccupancy {
            if !flipX && !flipZ { return occ }
            var c = occ.coords
            for i in 0..<occ.count {
                if flipX { c[i * 3] = lo3.x + hi3.x - c[i * 3] }
                if flipZ { c[i * 3 + 2] = lo3.z + hi3.z - c[i * 3 + 2] }
            }
            return PixalOccupancy(res: occ.res, coords: c)
        }
        var model = try voxels(from: occ, heightMM: heightMM, maxCells: settings.maxCells)
        var allInfos2 = allInfos
        if views.count >= 2, ProcessInfo.processInfo.environment["BRICOLO_NOORIENT"] == nil {
            // Le réseau peut livrer le volume dans quatre repères possibles par rapport aux photos : tel quel (A), retourné d'avant
            // en arrière avec les côtés échangés (B), tourné d'un demi-tour (C), ou retourné gauche-droite avec côtés échangés (D).
            // On garde l'hypothèse où les photos qui se recoupent se mettent le mieux d'accord sur la couleur des cases communes.
            let sA = allInfos.reduce(0) { $0 + silhouetteAgreement(model, $1) }
            let mA = colourMismatch(model, infos: allInfos)
            var bestM = mA, bestName = "A"
            var chosen: (VoxelModel, [ViewInfo])?
            var report = "ORIENT A sil \(String(format: "%.3f", sA)) couleur \(String(format: "%.2f", mA))"
            for (name, fx, fz, sg) in [("B", false, true, -1.0), ("C", true, true, 1.0), ("D", true, false, -1.0)] {
                guard let cand = try? voxels(from: oriented(fx, fz), heightMM: heightMM, maxCells: settings.maxCells) else { continue }
                let infosC = allInfos.map { ViewInfo(sil: $0.sil, cosT: $0.cosT, sinT: $0.sinT * sg, mmPerPx: $0.mmPerPx, cx: $0.cx, bottom: $0.bottom, sat: $0.sat, dist: $0.dist) }
                let sC = infosC.reduce(0) { $0 + silhouetteAgreement(cand, $1) }
                let mC = colourMismatch(cand, infos: infosC)
                report += " | \(name) sil \(String(format: "%.3f", sC)) couleur \(String(format: "%.2f", mC))"
                if mC < bestM * 0.85 && sC >= sA - 0.3 && mC < bestM { bestM = mC; bestName = name; var c = cand; c.sideSign = sg; chosen = (c, infosC) }
            }
            if ProcessInfo.processInfo.environment["BRICOLO_DEBUG"] != nil { FileHandle.standardError.write(Data((report + " → \(bestName)\n").utf8)) }
            if let (m, i) = chosen { model = m; allInfos2 = i }
        }
        // Chaque photo est comparée à la forme obtenue : si sa silhouette s'y retrouve (recouvrement suffisant), elle sert aux
        // couleurs de ses côtés ; sinon (pose ou cadrage différent) elle est ignorée et l'utilisateur est prévenu.
        let four = Set(views.map { $0.angle }).isSuperset(of: [0, 90, 180, 270])
        let scalesBefore = allInfos2.map { $0.mmPerPx }
        allInfos2 = registerViews(model, infos: allInfos2)
        // Les vues d'une même planche doivent avoir la même échelle (projection orthographique). Un écart marqué entre elles
        // trahit une planche en perspective : le résultat sera moins fiable, on le dit et on donne la consigne pour la regénérer.
        let ratios = zip(allInfos2, scalesBefore).map { $0.mmPerPx / $1 }
        if let lo = ratios.min(), let hi = ratios.max(), hi / lo > 1.12 {
            warn?(L.t("Les vues de la planche n'ont pas la même échelle (perspective ?) : le volume et les couleurs seront moins précis. Pour de meilleurs résultats, regénérez la planche avec : « 4 vues orthographiques (face, côté droit, dos, côté gauche), caméra à l'infini, sans perspective, même hauteur et même cadrage pour chaque vue, fond uni ».",
                      "The sheet's views are not at the same scale (perspective?): volume and colours will be less precise. For better results, regenerate the sheet with: “4 orthographic views (front, right, back, left), camera at infinity, no perspective, same height and framing in every view, plain background”."))
        }
        for (k, v) in views.enumerated() { model.viewCal[v.angle] = [allInfos2[k].cx, allInfos2[k].mmPerPx, allInfos2[k].bottom] }
        infos.append(allInfos2[views.firstIndex { $0.angle == front.angle } ?? 0])
        var ignored = [String]()
        for (k, v) in views.enumerated() where v.angle != front.angle {
            let inf = allInfos2[k]
            let q = silhouetteAgreement(model, inf)
            if q >= 0.5 { infos.append(inf) }
            else { ignored.append(v.angle == 90 ? L.t("côté droit", "right side") : v.angle == 270 ? L.t("côté gauche", "left side") : L.t("dos", "back")) }
        }
        if !ignored.isEmpty {
            warn?(L.t("Photo ignorée pour les couleurs : « \(ignored.joined(separator: ", ")) » ne correspond pas à la face (pose, cadrage ou objet différent). Utilisez des vues de la même image de référence.",
                      "Photo ignored for colours: “\(ignored.joined(separator: ", "))” does not match the front (different pose, framing or object). Use views of the same reference image."))
        }
        if ProcessInfo.processInfo.environment["BRICOLO_DEBUG"] != nil {
            FileHandle.standardError.write(Data("DET voxels \(model.filled.filter { $0 }.count) vues \(views.map { $0.silhouette.mask.filter { $0 }.count }) rgba \(views.map { v in v.silhouette.rgba.reduce(0) { ($0 &* 31 &+ Int($1)) & 0xFFFFFF } }) cal \(allInfos2.map { String(format: "%.3f/%.1f/%.1f", $0.mmPerPx, $0.cx, $0.bottom) })\n".utf8))
        }
        model.rawFilled = model.filled
        var hullAdded = [Bool](repeating: false, count: model.filled.count)
        if infos.count >= 2 { hullAdded = fillWithHull(&model, infos: infos, reach: Int(ProcessInfo.processInfo.environment["BRICOLO_REACH"] ?? "") ?? -(Int(ProcessInfo.processInfo.environment["BRICOLO_CLOSE"] ?? "") ?? 5)) }
        if ProcessInfo.processInfo.environment["BRICOLO_SYM"] != nil { symmetrizeDepth(&model) }   // désactivée par défaut : elle retire de la matière et perce des trous
        // Avec une seule direction photographiée, le dos reprend les couleurs de la face plutôt que d'être inventé.
        if ProcessInfo.processInfo.environment["BRICOLO_DEBUG"] != nil { var h = 0; for i in 0..<model.filled.count where model.filled[i] { h = (h &* 31 &+ Int(model.rgb[i].packed)) & 0xFFFFFF }; FileHandle.standardError.write(Data("DET hull n=\(model.filled.filter { $0 }.count) h=\(h)\n".utf8)) }
        if ProcessInfo.processInfo.environment["BRICOLO_DEBUG"] != nil { FileHandle.standardError.write(Data("DET infos \(infos.map { i in "\(i.cosT)/\(i.sinT)/\(i.cx)/\(i.bottom)/\(i.mmPerPx)/\(i.sat.reduce(0) { ($0 &* 31 &+ Int($1)) & 0xFFFFFF })/\(i.sil.rgba.reduce(0) { ($0 &* 31 &+ Int($1)) & 0xFFFFFF })" })\n".utf8)) }
        var seen = colorize(&model, infos: infos, minDot: Double(ProcessInfo.processInfo.environment["BRICOLO_MINDOT"] ?? "") ?? 0.3)
        if ProcessInfo.processInfo.environment["BRICOLO_DEBUG"] != nil { var h = 0; for i in 0..<model.filled.count where model.filled[i] { h = (h &* 31 &+ Int(model.rgb[i].packed)) & 0xFFFFFF }; FileHandle.standardError.write(Data("DET colorize n=\(model.filled.filter { $0 }.count) h=\(h)\n".utf8)) }
        if !four || infos.count < 4 { paintBackFromEdges(&model, seen: &seen) }
        if ProcessInfo.processInfo.environment["BRICOLO_HULLUNSEEN"] != nil { for i in 0..<seen.count where hullAdded[i] { seen[i] = false } }
        propagateColors(&model, seen: seen)
        if ProcessInfo.processInfo.environment["BRICOLO_DEBUG"] != nil { var h = 0; for i in 0..<model.filled.count where model.filled[i] { h = (h &* 31 &+ Int(model.rgb[i].packed)) & 0xFFFFFF }; FileHandle.standardError.write(Data("DET propag n=\(model.filled.filter { $0 }.count) h=\(h)\n".utf8)) }
        denoiseColors(&model)
        if ProcessInfo.processInfo.environment["BRICOLO_DEBUG"] != nil { var h = 0; for i in 0..<model.filled.count where model.filled[i] { h = (h &* 31 &+ Int(model.rgb[i].packed)) & 0xFFFFFF }; FileHandle.standardError.write(Data("DET denoise n=\(model.filled.filter { $0 }.count) h=\(h)\n".utf8)) }
        model.rgbPhoto = model.rgb
        posterizeColors(&model, clusters: settings.colorClusters)
        if ProcessInfo.processInfo.environment["BRICOLO_DEBUG"] != nil { var h = 0; for i in 0..<model.filled.count where model.filled[i] { h = (h &* 31 &+ Int(model.rgb[i].packed)) & 0xFFFFFF }; FileHandle.standardError.write(Data("DET poster n=\(model.filled.filter { $0 }.count) h=\(h)\n".utf8)) }
        return model
    }
}

extension Reconstructor {
    /// Recalage horizontal : le centre d'une photo (milieu de sa boîte englobante) n'est pas celui du corps quand une queue, un bras
    /// ou une aile dépasse d'un côté ; les couleurs seraient alors décalées (un œil manquant, l'autre au milieu). On cherche, pour
    /// chaque photo, le décalage qui fait le mieux coïncider la silhouette de la photo avec la projection du volume.
    /// Les ombres ne montrent un creux que du côté d'où ne vient pas la lumière : un toit qui déborde projette son ombre à gauche
    /// seulement, et le même creux à droite passe inaperçu. Quand l'objet est (presque) symétrique de gauche à droite, le côté
    /// qui montre le creux fait donc foi pour son jumeau : pour chaque paire de colonnes miroir, on garde la face la plus en retrait.
    /// Seulement les écarts de profondeur (les deux colonnes existent) ; une cheminée d'un seul côté n'est pas touchée.
    /// Garde-fou : l'objet doit être symétrique à plus de `BRICOLO_SYMIOU` (0,65 par défaut).
    static func symmetrizeDepth(_ m: inout VoxelModel) {
        let nx = m.nx, nz = m.nz, nl = m.nl
        let n = m.filled.count
        func mirrorIoU(_ s: Int) -> Double {
            var inter = 0, uni = 0
            for l in 0..<nl { for z in 0..<nz { for x in 0..<nx {
                let a = m.filled[(l * nz + z) * nx + x]
                let xm = s - x
                let b = xm >= 0 && xm < nx ? m.filled[(l * nz + z) * nx + xm] : false
                if a && b { inter += 1 }
                if a || b { uni += 1 }
            } } }
            return uni > 0 ? Double(inter) / Double(uni) : 0
        }
        var bestS = nx - 1, bestV = -1.0
        for s in max(0, nx - 5)...(nx + 3) { let v = mirrorIoU(s); if v > bestV { bestV = v; bestS = s } }
        let gate = Double(ProcessInfo.processInfo.environment["BRICOLO_SYMIOU"] ?? "") ?? 0.65
        if ProcessInfo.processInfo.environment["BRICOLO_DEBUG"] != nil { FileHandle.standardError.write(Data("SYM iou \(String(format: "%.3f", bestV)) axe \(bestS) \(bestV >= gate ? "appliquée" : "ignorée")\n".utf8)) }
        guard bestV >= gate else { return }
        var removed = 0
        for l in 0..<nl {
            for x in 0..<nx {
                let xm = bestS - x
                guard xm > x, xm < nx else { continue }
                func extent(_ xx: Int) -> (Int, Int)? {
                    var lo = -1, hi = -1
                    for z in 0..<nz where m.filled[(l * nz + z) * nx + xx] { if lo < 0 { lo = z }; hi = z }
                    return lo >= 0 ? (lo, hi) : nil
                }
                guard let a = extent(x), let b = extent(xm) else { continue }
                let lo = max(a.0, b.0), hi = min(a.1, b.1)
                guard lo <= hi else { continue }
                for xx in [x, xm] {
                    let e = xx == x ? a : b
                    if e.0 < lo - 1 { for z in e.0..<lo { let i = (l * nz + z) * nx + xx; if m.filled[i] { m.filled[i] = false; removed += 1 } } }
                    if e.1 > hi + 1 { for z in (hi + 1)...e.1 { let i = (l * nz + z) * nx + xx; if m.filled[i] { m.filled[i] = false; removed += 1 } } }
                }
            }
        }
        _ = n
        if ProcessInfo.processInfo.environment["BRICOLO_DEBUG"] != nil { FileHandle.standardError.write(Data("SYM cases retirées \(removed)\n".utf8)) }
    }

    static func registerViews(_ m: VoxelModel, infos: [ViewInfo]) -> [ViewInfo] {
        let nx = m.nx, nz = m.nz, nl = m.nl
        let offX = Double(nx) / 2, offZ = Double(nz) / 2
        return infos.map { v in
            // colonnes projetées du volume : (abscisse en mm dans la vue, hauteur en mm)
            var cols = [(u: Double, y: Double)]()
            var seenCol = Set<Int>()
            for l in 0..<nl {
                seenCol.removeAll(keepingCapacity: true)
                for iz in 0..<nz { for ix in 0..<nx where m.filled[m.idx(ix, iz, l)] {
                    let X = (Double(ix) + 0.5 - offX) * cellXZ, Z = (Double(iz) + 0.5 - offZ) * cellXZ
                    seenCol.insert(Int(((X * v.cosT - Z * v.sinT) / cellXZ).rounded(.down)))
                } }
                for k in seenCol { cols.append(((Double(k) + 0.5) * cellXZ, (Double(l) + 0.5) * cellY)) }
            }
            let w = v.sil.width, h = v.sil.height
            var photoPx = 0
            for y in v.sil.minY...v.sil.maxY { for x in v.sil.minX...v.sil.maxX where v.sil.mask[y * w + x] { photoPx += 1 } }
            // IoU entre la photo et la projection pour (centre, échelle, bas)
            func iou(_ cx: Double, _ mm: Double, _ bottom: Double) -> Double {
                var inter = 0
                for c in cols {
                    let px = Int(cx + c.u / mm), py = Int(bottom - c.y / mm)
                    if px >= 0, py >= 0, px < w, py < h, v.sil.mask[py * w + px] { inter += 1 }
                }
                let photoCells = Double(photoPx) * mm * mm / (cellXZ * cellY)
                let union = Double(cols.count) + photoCells - Double(inter)
                return union > 0 ? Double(inter) / union : 0
            }
            var cx = v.cx, mm = v.mmPerPx, bottom = v.bottom
            var best = iou(cx, mm, bottom)
            let w0 = Double(v.sil.bboxW), h0 = Double(v.sil.bboxH)
            // descente par coordonnées : décalage horizontal, échelle, hauteur, puis affinage (rapide, stable)
            for pass in 0..<2 {
                let span = pass == 0 ? 1.0 : 0.25
                let c0 = cx
                for d in stride(from: -0.15 * w0 * span, through: 0.15 * w0 * span, by: max(1, 0.01 * w0 * span)) {
                    let sc = iou(c0 + d, mm, bottom)
                    if sc > best + 1e-4 { best = sc; cx = c0 + d }
                }
                let mm0 = mm
                for f in stride(from: 1 - 0.15 * span, through: 1 + 0.15 * span, by: 0.01 * span + 0.0025) {
                    let m2 = mm0 * f
                    let sc = iou(cx, m2, bottom)
                    if sc > best + 1e-4 { best = sc; mm = m2 }
                }
                let b0 = bottom
                for d in stride(from: -0.08 * h0 * span, through: 0.08 * h0 * span, by: max(1, 0.005 * h0)) {
                    let sc = iou(cx, mm, b0 + d)
                    if sc > best + 1e-4 { best = sc; bottom = b0 + d }
                }
            }
            if ProcessInfo.processInfo.environment["BRICOLO_DEBUG"] != nil {
                FileHandle.standardError.write(Data("RECALAGE vue \(Int((atan2(v.sinT, v.cosT) * 180 / .pi).rounded())) : dx \(Int(cx - v.cx)) px, échelle ×\(String(format: "%.3f", mm / v.mmPerPx)), dy \(Int(bottom - v.bottom)) px, forme \(String(format: "%.3f", best))\n".utf8))
            }
            if ProcessInfo.processInfo.environment["BRICOLO_NOREG"] != nil { return v }
            return ViewInfo(sil: v.sil, cosT: v.cosT, sinT: v.sinT, mmPerPx: mm, cx: cx, bottom: bottom, sat: v.sat, dist: v.dist)
        }
    }

    /// La peau du réseau a des trous (vitres, parois fines, creux) : l'intérieur reste ouvert et on voit à travers la pièce.
    /// Une case vide est comblée quand elle est dans le volume commun des silhouettes de toutes les photos (« enveloppe visuelle »)
    /// ET proche de la matière déjà reconstruite : les creux qu'une vue révèle (entre les jambes, sous un bras) restent vides.
    @discardableResult
    static func fillWithHull(_ m: inout VoxelModel, infos: [ViewInfo], reach: Int = 3) -> [Bool] {
        let nx = m.nx, nz = m.nz, nl = m.nl
        let offX = Double(nx) / 2, offZ = Double(nz) / 2
        var inHull = [Bool](repeating: true, count: m.filled.count)
        for v in infos {
            let w = v.sil.width, h = v.sil.height
            for l in 0..<nl {
                let py = Int(v.bottom - (Double(l) + 0.5) * cellY / v.mmPerPx)
                for iz in 0..<nz { for ix in 0..<nx {
                    let i = m.idx(ix, iz, l)
                    guard inHull[i] else { continue }
                    let X = (Double(ix) + 0.5 - offX) * cellXZ, Z = (Double(iz) + 0.5 - offZ) * cellXZ
                    let px = Int(v.cx + (X * v.cosT - Z * v.sinT) / v.mmPerPx)
                    var inside = false
                    if py >= 0, py < h {
                        for dx in [0, -2, 2] where px + dx >= 0 && px + dx < w && v.sil.mask[py * w + px + dx] { inside = true; break }
                    }
                    if !inside { inHull[i] = false }
                } }
            }
        }
        // proximité de la matière : dilatations successives (6 voisins)
        var near = m.filled
        if reach < 0 {
            // Fermeture : une case vide n'est comblée que si de la matière l'encadre de part et d'autre sur un même axe, à moins de
            // `-reach` cases. Elle rebouche les trous de la peau sans jamais gonfler une surface : les ailes ne s'étirent plus vers
            // l'avant, les renfoncements (dessous d'un toit, creux d'une courbe) restent des renfoncements.
            let r = -reach
            near = [Bool](repeating: false, count: m.filled.count)
            let src = m.filled
            for l in 0..<nl { for z in 0..<nz { for x in 0..<nx {
                let i = (l * nz + z) * nx + x
                if src[i] { near[i] = true; continue }
                func between(_ dx: Int, _ dz: Int, _ dl: Int) -> Bool {
                    var a = false, b = false
                    for t in 1...r {
                        if !a { let X = x - dx * t, Z = z - dz * t, L = l - dl * t; if X >= 0, Z >= 0, L >= 0, X < nx, Z < nz, L < nl, src[(L * nz + Z) * nx + X] { a = true } }
                        if !b { let X = x + dx * t, Z = z + dz * t, L = l + dl * t; if X >= 0, Z >= 0, L >= 0, X < nx, Z < nz, L < nl, src[(L * nz + Z) * nx + X] { b = true } }
                        if a && b { return true }
                    }
                    return false
                }
                if between(1, 0, 0) || between(0, 1, 0) || between(0, 0, 1) { near[i] = true }
            } } }
        }
        for _ in 0..<max(0, reach) {
            var next = near
            for l in 0..<nl { for z in 0..<nz { for x in 0..<nx {
                let i = (l * nz + z) * nx + x
                if near[i] { continue }
                if (x > 0 && near[i - 1]) || (x < nx - 1 && near[i + 1]) || (z > 0 && near[i - nx]) || (z < nz - 1 && near[i + nx])
                    || (l > 0 && near[i - nx * nz]) || (l < nl - 1 && near[i + nx * nz]) { next[i] = true }
            } } }
            near = next
        }
        var added = [Bool](repeating: false, count: m.filled.count)
        for i in 0..<m.filled.count where !m.filled[i] && inHull[i] && near[i] { m.filled[i] = true; added[i] = true }
        // Cavités fermées (vides enfermés par la matière, invisibles de l'extérieur) : comblées, un modèle en briques n'a pas d'intérieur à vide.
        var outside = [Bool](repeating: false, count: m.filled.count), stack = [Int]()
        func push(_ i: Int) { if !m.filled[i] && !outside[i] { outside[i] = true; stack.append(i) } }
        for l in 0..<nl { for z in 0..<nz { for x in 0..<nx where l == 0 || l == nl - 1 || z == 0 || z == nz - 1 || x == 0 || x == nx - 1 { push((l * nz + z) * nx + x) } } }
        while let i = stack.popLast() {
            let x = i % nx, z = (i / nx) % nz, l = i / (nx * nz)
            if x > 0 { push(i - 1) }; if x < nx - 1 { push(i + 1) }
            if z > 0 { push(i - nx) }; if z < nz - 1 { push(i + nx) }
            if l > 0 { push(i - nx * nz) }; if l < nl - 1 { push(i + nx * nz) }
        }
        for i in 0..<m.filled.count where !m.filled[i] && !outside[i] { m.filled[i] = true; added[i] = true }
        return added
    }
}
