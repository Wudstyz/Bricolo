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
    static func writeViews(_ views: [PhotoView], to dir: URL, multi: Bool) throws -> [URL] {
        let chosen: [PhotoView]
        if multi {
            chosen = [0, 90, 180, 270].compactMap { a in views.first { $0.angle == a } }
        } else {
            chosen = [views.first { $0.angle == 0 } ?? views[0]]
        }
        guard !chosen.isEmpty else { throw PixalError.noObject }
        let maxH = Double(chosen.map { $0.silhouette.bboxH }.max() ?? 1)
        let scale = 1024.0 * 0.85 / maxH
        var urls = [URL]()
        for (i, v) in chosen.enumerated() {
            let s = v.silhouette
            let n = 1024
            var px = [UInt8](repeating: 0, count: n * n * 4)
            let ow = max(1, Int(Double(s.bboxW) * scale)), oh = max(1, Int(Double(s.bboxH) * scale))
            let ox = (n - ow) / 2, oy = (n - oh) / 2
            for y in 0..<oh { for x in 0..<ow {
                let sx = min(s.width - 1, s.minX + Int(Double(x) / scale)), sy = min(s.height - 1, s.minY + Int(Double(y) / scale))
                let qx = ox + x, qy = oy + y
                guard qx >= 0, qy >= 0, qx < n, qy < n, s.mask[sy * s.width + sx] else { continue }
                let p = (sy * s.width + sx) * 4, q = (qy * n + qx) * 4
                px[q] = s.rgba[p]; px[q + 1] = s.rgba[p + 1]; px[q + 2] = s.rgba[p + 2]; px[q + 3] = 255
            } }
            let url = dir.appendingPathComponent(multi ? "view\(i).png" : "front.png")
            try writePNG(px, size: n, to: url)
            urls.append(url)
        }
        if multi && chosen.count != 4 { throw PixalError.failed("4 vues requises") }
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
        let multi = views.count >= 4 && Set(views.map { $0.angle }).isSuperset(of: [0, 90, 180, 270])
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
        for i in 0..<n {
            let X = (Double(occ.coords[i * 3]) + 0.5 - cx) * unit, Z = (Double(occ.coords[i * 3 + 2]) + 0.5 - cz) * unit
            let Y = (Double(occ.coords[i * 3 + 1]) + 0.5 - Double(lo.y)) * unit
            let ix = Int((X / cellXZ + Double(nx) / 2).rounded(.down)), iz = Int((Z / cellXZ + Double(nz) / 2).rounded(.down)), l = Int((Y / cellY).rounded(.down))
            guard ix >= 0, iz >= 0, l >= 0, ix < nx, iz < nz, l < nl else { continue }
            count[(l * nz + iz) * nx + ix] += 1
        }
        let blockVol = (cellXZ / unit) * (cellXZ / unit) * (cellY / unit)
        let threshold = Int32(max(1, blockVol * 0.12))
        // Dehors : on inonde depuis l'extérieur à travers les cases sans voxel ; ce qui reste est enfermé donc plein.
        var outside = [Bool](repeating: false, count: nx * nz * nl)
        var stack = [Int]()
        func seed(_ i: Int) { if count[i] == 0 && !outside[i] { outside[i] = true; stack.append(i) } }
        for l in 0..<nl { for z in 0..<nz { for x in 0..<nx where l == 0 || l == nl - 1 || z == 0 || z == nz - 1 || x == 0 || x == nx - 1 { seed((l * nz + z) * nx + x) } } }
        while let i = stack.popLast() {
            let x = i % nx, z = (i / nx) % nz, l = i / (nx * nz)
            if x > 0 { seed(i - 1) }; if x < nx - 1 { seed(i + 1) }
            if z > 0 { seed(i - nx) }; if z < nz - 1 { seed(i + nx) }
            if l > 0 { seed(i - nx * nz) }; if l < nl - 1 { seed(i + nx * nz) }
        }
        var model = VoxelModel(nx: nx, nz: nz, nl: nl)
        for i in 0..<count.count where count[i] >= threshold || (count[i] == 0 && !outside[i]) { model.filled[i] = true }
        return model
    }

    /// Reconstruction par réseau : le volume vient du réseau, les photos ne servent qu'aux couleurs.
    public static func reconstructPixal(views: [PhotoView], settings: ReconstructionSettings, runner: PixalRunner,
                                        progress: @escaping @Sendable (Double, String) -> Void) throws -> VoxelModel {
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
        var model = try voxels(from: occ, heightMM: heightMM, maxCells: settings.maxCells)
        var infos = [ViewInfo]()
        for v in views {
            let s = v.silhouette, th = Double(v.angle) * .pi / 180
            infos.append(ViewInfo(sil: s, cosT: cos(th), sinT: sin(th), mmPerPx: heightMM / Double(s.bboxH),
                                  cx: Double(s.minX + s.maxX + 1) / 2, bottom: Double(s.maxY + 1), sat: integral(s), dist: nil))
        }
        // Avec une seule direction photographiée, le dos reprend les couleurs de la face plutôt que d'être inventé.
        let seen = colorize(&model, infos: infos, minDot: views.count >= 3 ? 0.3 : -.infinity)
        propagateColors(&model, seen: seen)
        denoiseColors(&model)
        posterizeColors(&model, clusters: settings.colorClusters)
        return model
    }
}
