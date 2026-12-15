import Foundation
import CoreGraphics
import ImageIO
import simd

// MARK: - Maillage 3D : lecture OBJ / STL / PLY avec couleurs (matériaux, textures, couleurs de sommets)

public struct MeshTexture: Sendable {
    public let width: Int, height: Int
    public let rgba: [UInt8]
    func sample(u: Float, v: Float) -> RGB8 {
        // origine UV en bas à gauche, les pixels sont stockés de haut en bas ; répétition de la texture
        let fu = u - u.rounded(.down), fv = v - v.rounded(.down)
        let x = min(width - 1, max(0, Int(fu * Float(width)))), y = min(height - 1, max(0, Int((1 - fv) * Float(height))))
        let i = (y * width + x) * 4
        return RGB8(r: rgba[i], g: rgba[i + 1], b: rgba[i + 2])
    }
}

public struct MeshMaterial: Sendable {
    public var color: RGB8
    public var texture: Int?          // indice dans Mesh.textures
}

public struct Mesh: Sendable {
    /// 3 sommets par triangle, à la suite (coins dupliqués : simple et sans indirection).
    public var pos: [SIMD3<Float>] = []
    public var uv: [SIMD2<Float>] = []        // 3 par triangle, vide si le fichier n'a pas d'UV
    public var vcol: [SIMD3<Float>] = []      // 3 par triangle, 0…1, vide s'il n'y a pas de couleur de sommet
    public var mat: [Int32] = []              // un matériau par triangle (−1 = aucun)
    public var materials: [MeshMaterial] = []
    public var textures: [MeshTexture] = []
    public var triangleCount: Int { pos.count / 3 }
    public var hasColor: Bool { !vcol.isEmpty || materials.contains { $0.texture != nil } || Set(materials.map { $0.color.packed }).count > 1 }
    public var hasTextureMissing = false      // des UV et un matériau texturé existent mais l'image est introuvable
    public var wantsTexture = false           // le fichier a des UV mais aucune texture n'a pu être trouvée
    public init() {}

    public var bounds: (min: SIMD3<Float>, max: SIMD3<Float>) {
        var lo = SIMD3<Float>(repeating: .infinity), hi = SIMD3<Float>(repeating: -.infinity)
        for p in pos { lo = pointwiseMin(lo, p); hi = pointwiseMax(hi, p) }
        return (lo, hi)
    }
}

public enum MeshError: Error, LocalizedError {
    case unsupported(String), empty, unreadable, tooLarge
    public var errorDescription: String? {
        switch self {
        case .unsupported(let e): return L.t("Format non pris en charge : .\(e). Utilise OBJ, STL ou PLY.", "Unsupported format: .\(e). Use OBJ, STL or PLY.")
        case .empty: return L.t("Le fichier ne contient aucun triangle.", "The file contains no triangle.")
        case .unreadable: return L.t("Fichier illisible.", "Unreadable file.")
        case .tooLarge: return L.t("Taille demandée trop grande pour la mémoire : réduis le nombre de tenons.", "Requested size too large for memory: reduce the stud count.")
        }
    }
}

public enum MeshLoader {
    public static func load(url: URL, textureOverride: URL? = nil) throws -> Mesh {
        var mesh: Mesh
        switch url.pathExtension.lowercased() {
        case "obj": mesh = try loadOBJ(url)
        case "stl": mesh = try loadSTL(url)
        case "ply": mesh = try loadPLY(url)
        case let e: throw MeshError.unsupported(e)
        }
        guard mesh.triangleCount > 0 else { throw MeshError.empty }
        if let t = textureOverride, let tex = loadTexture(t), !mesh.uv.isEmpty {
            mesh.textures = [tex]
            if mesh.materials.isEmpty { mesh.materials = [MeshMaterial(color: RGB8(r: 200, g: 200, b: 200), texture: 0)]; mesh.mat = [Int32](repeating: 0, count: mesh.triangleCount) }
            else { for i in mesh.materials.indices { mesh.materials[i].texture = 0 } }
            mesh.wantsTexture = false
        }
        return mesh
    }

    // MARK: OBJ

    static func loadOBJ(_ url: URL) throws -> Mesh {
        guard let data = try? Data(contentsOf: url) else { throw MeshError.unreadable }
        let text = String(decoding: data, as: UTF8.self)
        var P = [SIMD3<Float>](), C = [SIMD3<Float>](), T = [SIMD2<Float>]()
        var mesh = Mesh()
        var matIndex = [String: Int32](), curMat: Int32 = -1
        var anyVertexColor = false
        let dir = url.deletingLastPathComponent()
        var textureCache = [String: Int]()
        func texture(at path: String) -> Int? {
            let u = path.hasPrefix("/") ? URL(fileURLWithPath: path) : dir.appendingPathComponent(path.replacingOccurrences(of: "\\", with: "/"))
            if let i = textureCache[u.path] { return i }
            guard let t = loadTexture(u) else { return nil }
            mesh.textures.append(t); textureCache[u.path] = mesh.textures.count - 1
            return mesh.textures.count - 1
        }
        func loadMTL(_ name: String) {
            let u = dir.appendingPathComponent(name)
            guard let s = try? String(contentsOf: u, encoding: .utf8) else { return }
            var cur = -1
            for raw in s.split(whereSeparator: \.isNewline) {
                let t = raw.split(separator: " ", omittingEmptySubsequences: true).map(String.init)
                guard let k = t.first?.lowercased() else { continue }
                if k == "newmtl", t.count > 1 {
                    let nm = t[1...].joined(separator: " ")
                    mesh.materials.append(MeshMaterial(color: RGB8(r: 204, g: 204, b: 204), texture: nil))
                    cur = mesh.materials.count - 1; matIndex[nm] = Int32(cur)
                } else if cur >= 0, k == "kd", t.count >= 4, let r = Float(t[1]), let g = Float(t[2]), let b = Float(t[3]) {
                    mesh.materials[cur].color = RGB8(r: UInt8(max(0, min(255, r * 255))), g: UInt8(max(0, min(255, g * 255))), b: UInt8(max(0, min(255, b * 255))))
                } else if cur >= 0, k == "map_kd", t.count >= 2 {
                    mesh.materials[cur].texture = texture(at: t.last!)
                }
            }
        }
        var hasUV = false
        for raw in text.split(whereSeparator: \.isNewline) {
            let line = raw.drop { $0 == " " || $0 == "\t" }
            if line.hasPrefix("v ") {
                let t = line.dropFirst(2).split(separator: " ", omittingEmptySubsequences: true).compactMap { Float($0) }
                guard t.count >= 3 else { continue }
                P.append(SIMD3(t[0], t[1], t[2]))
                if t.count >= 6 { C.append(SIMD3(t[3], t[4], t[5])); anyVertexColor = true } else { C.append(SIMD3(-1, -1, -1)) }
            } else if line.hasPrefix("vt ") {
                let t = line.dropFirst(3).split(separator: " ", omittingEmptySubsequences: true).compactMap { Float($0) }
                if t.count >= 2 { T.append(SIMD2(t[0], t[1])) }
            } else if line.hasPrefix("f ") {
                var corners = [(Int, Int)]()
                for tok in line.dropFirst(2).split(separator: " ", omittingEmptySubsequences: true) {
                    let a = tok.split(separator: "/", omittingEmptySubsequences: false)
                    guard let vi = Int(a[0]) else { continue }
                    let v = vi < 0 ? P.count + vi : vi - 1
                    var t = -1
                    if a.count > 1, let ti = Int(a[1]) { t = ti < 0 ? T.count + ti : ti - 1 }
                    guard v >= 0, v < P.count else { continue }
                    corners.append((v, t))
                }
                guard corners.count >= 3 else { continue }
                for k in 1..<(corners.count - 1) {
                    for c in [corners[0], corners[k], corners[k + 1]] {
                        mesh.pos.append(P[c.0])
                        mesh.uv.append(c.1 >= 0 && c.1 < T.count ? T[c.1] : SIMD2(0, 0))
                        if c.1 >= 0 { hasUV = true }
                        if anyVertexColor { let col = C[c.0]; mesh.vcol.append(col.x < 0 ? SIMD3(0.8, 0.8, 0.8) : col) }
                    }
                    mesh.mat.append(curMat)
                }
            } else if line.hasPrefix("mtllib ") {
                for n in line.dropFirst(7).split(separator: " ") { loadMTL(String(n)) }
            } else if line.hasPrefix("usemtl ") {
                curMat = matIndex[String(line.dropFirst(7)).trimmingCharacters(in: .whitespaces)] ?? -1
            }
        }
        if !hasUV { mesh.uv = [] }
        // Les couleurs de sommets doivent avoir une entrée par coin ; sinon on les abandonne.
        if mesh.vcol.count != mesh.pos.count { mesh.vcol = [] }
        // Des UV sans texture lisible : on cherche une image voisine du fichier (nom.png, nom_texture.png…).
        if hasUV, !mesh.textures.contains(where: { _ in true }) {
            let base = url.deletingPathExtension().lastPathComponent
            let names = [base, base + "_texture", base + "_diffuse", base + "_color", base + "_albedo", "texture", "diffuse"]
            outer: for n in names { for e in ["png", "jpg", "jpeg"] {
                let u = dir.appendingPathComponent(n + "." + e)
                if let tex = loadTexture(u) { mesh.textures = [tex]; break outer }
            } }
            if mesh.textures.isEmpty {
                // Dernier recours : une image du dossier dont le nom évoque une texture, ou la seule image présente.
                let imgs = ((try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []).filter { ["png", "jpg", "jpeg"].contains($0.pathExtension.lowercased()) }
                let key = ["texture", "diffuse", "color", "colour", "albedo", "basecolor", "base_color", "map_kd"]
                let pick = imgs.first { u in key.contains { u.lastPathComponent.lowercased().contains($0) } } ?? (imgs.count == 1 ? imgs.first : nil)
                if let u = pick, let tex = loadTexture(u) { mesh.textures = [tex] }
            }
            if mesh.textures.isEmpty { mesh.wantsTexture = true }
            else {
                if mesh.materials.isEmpty { mesh.materials = [MeshMaterial(color: RGB8(r: 200, g: 200, b: 200), texture: 0)]; mesh.mat = [Int32](repeating: 0, count: mesh.triangleCount) }
                else { for i in mesh.materials.indices { mesh.materials[i].texture = 0 } }
            }
        }
        return mesh
    }

    // MARK: STL

    static func loadSTL(_ url: URL) throws -> Mesh {
        guard let data = try? Data(contentsOf: url), data.count > 15 else { throw MeshError.unreadable }
        var mesh = Mesh()
        let count = data.count >= 84 ? Int(data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 80, as: UInt32.self) }) : 0
        if data.count == 84 + 50 * count && count > 0 {
            mesh.pos.reserveCapacity(count * 3)
            data.withUnsafeBytes { raw in
                for t in 0..<count {
                    let o = 84 + t * 50 + 12
                    for k in 0..<3 {
                        let x = raw.loadUnaligned(fromByteOffset: o + k * 12, as: Float.self), y = raw.loadUnaligned(fromByteOffset: o + k * 12 + 4, as: Float.self), z = raw.loadUnaligned(fromByteOffset: o + k * 12 + 8, as: Float.self)
                        mesh.pos.append(SIMD3(x, y, z))
                    }
                }
            }
        } else {
            let text = String(decoding: data, as: UTF8.self)
            for raw in text.split(whereSeparator: \.isNewline) {
                let line = raw.drop { $0 == " " || $0 == "\t" }
                if line.hasPrefix("vertex") {
                    let t = line.dropFirst(6).split(separator: " ", omittingEmptySubsequences: true).compactMap { Float($0) }
                    if t.count >= 3 { mesh.pos.append(SIMD3(t[0], t[1], t[2])) }
                }
            }
            mesh.pos.removeLast(mesh.pos.count % 3)
        }
        return mesh
    }

    // MARK: PLY (ASCII et binaire little/big endian, couleurs de sommets)

    static func loadPLY(_ url: URL) throws -> Mesh {
        guard let data = try? Data(contentsOf: url) else { throw MeshError.unreadable }
        guard let endRange = data.range(of: Data("end_header".utf8)) else { throw MeshError.unreadable }
        let header = String(decoding: data[..<endRange.upperBound], as: UTF8.self)
        var bodyStart = endRange.upperBound
        while bodyStart < data.count, data[bodyStart] != 10 { bodyStart += 1 }
        bodyStart += 1
        struct Prop { var name: String; var type: String; var listCount: String? }
        var format = "ascii"
        var elements = [(name: String, count: Int, props: [Prop])]()
        for l in header.split(whereSeparator: \.isNewline) {
            let t = l.split(separator: " ").map(String.init)
            if t.first == "format", t.count > 1 { format = t[1] }
            else if t.first == "element", t.count >= 3 { elements.append((t[1], Int(t[2]) ?? 0, [])) }
            else if t.first == "property", !elements.isEmpty {
                if t.count >= 5, t[1] == "list" { elements[elements.count - 1].props.append(Prop(name: t[4], type: t[3], listCount: t[2])) }
                else if t.count >= 3 { elements[elements.count - 1].props.append(Prop(name: t[2], type: t[1], listCount: nil)) }
            }
        }
        func size(_ t: String) -> Int {
            switch t { case "char", "uchar", "int8", "uint8": return 1; case "short", "ushort", "int16", "uint16": return 2
            case "double", "float64": return 8; default: return 4 }
        }
        let big = format == "binary_big_endian"
        var V = [SIMD3<Float>](), Cc = [SIMD3<Float>]()
        var mesh = Mesh()
        var anyColor = false
        var tris = [(Int, Int, Int)]()
        var pos = bodyStart
        let bytes = [UInt8](data)
        func readNum(_ t: String) -> Double {
            let n = size(t)
            guard pos + n <= bytes.count else { pos += n; return 0 }
            var raw: UInt64 = 0
            if big { for i in 0..<n { raw = (raw << 8) | UInt64(bytes[pos + i]) } } else { for i in (0..<n).reversed() { raw = (raw << 8) | UInt64(bytes[pos + i]) } }
            pos += n
            switch t {
            case "float", "float32": return Double(Float(bitPattern: UInt32(truncatingIfNeeded: raw)))
            case "double", "float64": return Double(bitPattern: raw)
            case "char", "int8": return Double(Int8(truncatingIfNeeded: raw))
            case "short", "int16": return Double(Int16(truncatingIfNeeded: raw))
            case "int", "int32": return Double(Int32(truncatingIfNeeded: raw))
            default: return Double(raw)
            }
        }
        var asciiTokens = [Substring]()
        var ai = 0
        if format == "ascii" { asciiTokens = String(decoding: data[bodyStart...], as: UTF8.self).split(whereSeparator: { $0 == " " || $0.isNewline }) }
        func next(_ t: String) -> Double {
            if format == "ascii" { defer { ai += 1 }; return ai < asciiTokens.count ? (Double(asciiTokens[ai]) ?? 0) : 0 }
            return readNum(t)
        }
        for el in elements {
            for _ in 0..<el.count {
                if el.name == "vertex" {
                    var p = SIMD3<Float>(0, 0, 0), c = SIMD3<Float>(0.8, 0.8, 0.8)
                    for pr in el.props {
                        if pr.listCount != nil { let n = Int(next(pr.listCount!)); for _ in 0..<n { _ = next(pr.type) }; continue }
                        let v = next(pr.type)
                        switch pr.name {
                        case "x": p.x = Float(v); case "y": p.y = Float(v); case "z": p.z = Float(v)
                        case "red", "r": c.x = Float(v / (pr.type.contains("float") ? 1 : 255)); anyColor = true
                        case "green", "g": c.y = Float(v / (pr.type.contains("float") ? 1 : 255))
                        case "blue", "b": c.z = Float(v / (pr.type.contains("float") ? 1 : 255))
                        default: break
                        }
                    }
                    V.append(p); Cc.append(c)
                } else if el.name == "face" {
                    for pr in el.props {
                        if let lc = pr.listCount {
                            let n = Int(next(lc)); var idx = [Int]()
                            for _ in 0..<n { idx.append(Int(next(pr.type))) }
                            if pr.name == "vertex_indices" || pr.name == "vertex_index", n >= 3 { for k in 1..<(n - 1) { tris.append((idx[0], idx[k], idx[k + 1])) } }
                        } else { _ = next(pr.type) }
                    }
                } else {
                    for pr in el.props { if let lc = pr.listCount { let n = Int(next(lc)); for _ in 0..<n { _ = next(pr.type) } } else { _ = next(pr.type) } }
                }
            }
        }
        for (a, b, c) in tris where a < V.count && b < V.count && c < V.count && a >= 0 && b >= 0 && c >= 0 {
            mesh.pos += [V[a], V[b], V[c]]
            if anyColor { mesh.vcol += [Cc[a], Cc[b], Cc[c]] }
        }
        return mesh
    }

    // MARK: textures

    static func loadTexture(_ url: URL) -> MeshTexture? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil), let img = CGImageSourceCreateImageAtIndex(src, 0, nil) else { return nil }
        let w = img.width, h = img.height
        guard w > 0, h > 0, let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
        guard let p = ctx.data else { return nil }
        return MeshTexture(width: w, height: h, rgba: [UInt8](UnsafeBufferPointer(start: p.assumingMemoryBound(to: UInt8.self), count: w * h * 4)))
    }
}

// MARK: - Maillage → grille de briques

public enum MeshUp: String, CaseIterable, Sendable { case y, z, negY, negZ }

public struct MeshVoxelOptions: Sendable {
    public var studs = 48                 // plus grande dimension horizontale, en tenons
    public var up: MeshUp = .y
    public var yawQuarter = 0             // quarts de tour autour de la verticale
    public var defaultColor = RGB8(r: 200, g: 200, b: 205)   // pour les fichiers sans couleur (STL…)
    public var colorClusters = 8
    public var minSub = 8                 // sous-cases pleines (sur 32) pour qu'une case compte
    public init() {}
}

public enum MeshImport {
    /// Transforme un point du fichier en (horizontal x, horizontal z, hauteur) selon l'axe vertical choisi et la rotation.
    @inline(__always) public static func map(_ p: SIMD3<Float>, _ o: MeshVoxelOptions) -> SIMD3<Float> {
        var a: Float, b: Float, h: Float
        switch o.up {
        case .y: a = p.x; b = p.z; h = p.y
        case .negY: a = p.x; b = -p.z; h = -p.y
        case .z: a = p.x; b = -p.y; h = p.z
        case .negZ: a = p.x; b = p.y; h = -p.z
        }
        switch ((o.yawQuarter % 4) + 4) % 4 {
        case 1: (a, b) = (b, -a)
        case 2: (a, b) = (-a, -b)
        case 3: (a, b) = (-b, a)
        default: break
        }
        return SIMD3(a, b, h)
    }

    public static func color(_ mesh: Mesh, tri t: Int, u: Float, v: Float, w: Float, fallback: RGB8) -> RGB8 {
        let m = Int(mesh.mat[t])
        if !mesh.vcol.isEmpty {
            let c = mesh.vcol[t * 3] * u + mesh.vcol[t * 3 + 1] * v + mesh.vcol[t * 3 + 2] * w
            return RGB8(r: UInt8(max(0, min(255, c.x * 255))), g: UInt8(max(0, min(255, c.y * 255))), b: UInt8(max(0, min(255, c.z * 255))))
        }
        if m >= 0, m < mesh.materials.count {
            let mt = mesh.materials[m]
            if let ti = mt.texture, ti < mesh.textures.count, !mesh.uv.isEmpty {
                let uvp = mesh.uv[t * 3] * u + mesh.uv[t * 3 + 1] * v + mesh.uv[t * 3 + 2] * w
                return mesh.textures[ti].sample(u: uvp.x, v: uvp.y)
            }
            // Un matériau uniforme blanc/gris par défaut ne dit rien : la couleur choisie par l'utilisateur prend le relais.
            if mesh.hasColor { return mt.color }
        }
        return fallback
    }

    public static func voxelize(_ mesh: Mesh, options o: MeshVoxelOptions, progress: (@Sendable (Double, String) -> Void)? = nil) throws -> VoxelModel {
        progress?(0.02, L.t("Lecture du maillage", "Reading the mesh"))
        // 1. Dimensions dans le repère de la grille.
        var lo = SIMD3<Float>(repeating: .infinity), hi = SIMD3<Float>(repeating: -.infinity)
        for p in mesh.pos { let q = map(p, o); lo = pointwiseMin(lo, q); hi = pointwiseMax(hi, q) }
        let ext = hi - lo
        guard ext.x.isFinite, max(ext.x, ext.y) > 0, ext.z > 0 else { throw MeshError.empty }
        let cellXZ = Float(Reconstructor.cellXZ), cellY = Float(Reconstructor.cellY)
        let s = Float(o.studs) * cellXZ / max(ext.x, ext.y)           // mm par unité du fichier
        let nx = max(1, Int((ext.x * s / cellXZ).rounded(.up))), nz = max(1, Int((ext.y * s / cellXZ).rounded(.up))), nl = max(1, Int((ext.z * s / cellY).rounded(.up)))
        let fx = nx * 4, fz = nz * 4, fy = nl * 2
        guard fx * fz * fy <= 160_000_000 else { throw MeshError.tooLarge }
        var model = VoxelModel(nx: nx, nz: nz, nl: nl)
        let cells = nx * nz * nl
        var surf = [UInt8](repeating: 0, count: fx * fz * fy)
        var sum = [Float](repeating: 0, count: cells * 3), cnt = [Float](repeating: 0, count: cells)
        // pas d'échantillonnage : une demi sous-case, en unités de grille fine
        let sub = SIMD3<Float>(cellXZ / 4, cellXZ / 4, cellY / 2)       // mm par sous-case (x, z, hauteur)
        let k = SIMD3<Float>(repeating: s) / sub
        let nTri = mesh.triangleCount
        progress?(0.08, L.t("Surface du modèle", "Model surface"))
        for t in 0..<nTri {
            let a = (map(mesh.pos[t * 3], o) - lo) * k, b = (map(mesh.pos[t * 3 + 1], o) - lo) * k, c = (map(mesh.pos[t * 3 + 2], o) - lo) * k
            let e = max(simd_length(b - a), max(simd_length(c - b), simd_length(a - c)))
            let n = max(1, Int((e / 0.45).rounded(.up)))
            for i in 0...n { for j in 0...(n - i) {
                let u = Float(i) / Float(n), v = Float(j) / Float(n), w = 1 - u - v
                let p = a * w + b * u + c * v
                let ix = min(fx - 1, max(0, Int(p.x))), iz = min(fz - 1, max(0, Int(p.y))), iy = min(fy - 1, max(0, Int(p.z)))
                surf[(iy * fz + iz) * fx + ix] = 1
                let col = color(mesh, tri: t, u: u, v: v, w: w, fallback: o.defaultColor)
                let ci = ((iy / 2) * nz + iz / 4) * nx + ix / 4
                sum[ci * 3] += Float(col.r); sum[ci * 3 + 1] += Float(col.g); sum[ci * 3 + 2] += Float(col.b); cnt[ci] += 1
            } }
            if t & 0x3FFF == 0 { progress?(0.08 + 0.30 * Double(t) / Double(nTri), L.t("Surface du modèle", "Model surface")) }
        }
        // 2. Intérieur : remplissage depuis l'extérieur à travers tout ce qui n'est ni surface ni voisin direct de la surface.
        progress?(0.40, L.t("Intérieur du modèle", "Model interior"))
        @inline(__always) func at(_ x: Int, _ z: Int, _ y: Int) -> Int { (y * fz + z) * fx + x }
        func barrier(_ x: Int, _ z: Int, _ y: Int) -> Bool {
            if surf[at(x, z, y)] != 0 { return true }
            if x > 0 && surf[at(x - 1, z, y)] != 0 { return true }
            if x < fx - 1 && surf[at(x + 1, z, y)] != 0 { return true }
            if z > 0 && surf[at(x, z - 1, y)] != 0 { return true }
            if z < fz - 1 && surf[at(x, z + 1, y)] != 0 { return true }
            if y > 0 && surf[at(x, z, y - 1)] != 0 { return true }
            if y < fy - 1 && surf[at(x, z, y + 1)] != 0 { return true }
            return false
        }
        var reached = [Bool](repeating: false, count: fx * fz * fy)
        var frontier = [Int32](), nextF = [Int32]()
        func seed(_ x: Int, _ z: Int, _ y: Int) { let i = at(x, z, y); if !reached[i] && !barrier(x, z, y) { reached[i] = true; frontier.append(Int32(i)) } }
        for y in 0..<fy { for z in 0..<fz { seed(0, z, y); seed(fx - 1, z, y) } }
        for y in 0..<fy { for x in 0..<fx { seed(x, 0, y); seed(x, fz - 1, y) } }
        for z in 0..<fz { for x in 0..<fx { seed(x, z, 0); seed(x, z, fy - 1) } }
        while !frontier.isEmpty {
            nextF.removeAll(keepingCapacity: true)
            for i32 in frontier {
                let i = Int(i32); let x = i % fx, z = (i / fx) % fz, y = i / (fx * fz)
                func go(_ xx: Int, _ zz: Int, _ yy: Int) {
                    guard xx >= 0, zz >= 0, yy >= 0, xx < fx, zz < fz, yy < fy else { return }
                    let j = at(xx, zz, yy)
                    if !reached[j] && !barrier(xx, zz, yy) { reached[j] = true; nextF.append(Int32(j)) }
                }
                go(x - 1, z, y); go(x + 1, z, y); go(x, z - 1, y); go(x, z + 1, y); go(x, z, y - 1); go(x, z, y + 1)
            }
            swap(&frontier, &nextF)
        }
        // plein = surface, intérieur (ni atteint ni barrière), ou bande intérieure collée à la surface
        var solid = [Bool](repeating: false, count: fx * fz * fy)
        for y in 0..<fy { for z in 0..<fz { for x in 0..<fx {
            let i = at(x, z, y)
            if surf[i] != 0 { solid[i] = true; continue }
            if reached[i] { continue }
            if !barrier(x, z, y) { solid[i] = true; continue }
            // bande : pleine seulement si un voisin est intérieur
            let nb = [(x - 1, z, y), (x + 1, z, y), (x, z - 1, y), (x, z + 1, y), (x, z, y - 1), (x, z, y + 1)]
            for (xx, zz, yy) in nb where xx >= 0 && zz >= 0 && yy >= 0 && xx < fx && zz < fz && yy < fy {
                let j = at(xx, zz, yy)
                if surf[j] == 0 && !reached[j] && !barrier(xx, zz, yy) { solid[i] = true; break }
            }
        } } }
        // Surface ouverte (théière, vase, tasse : dessus ou dessous absent) : le remplissage 3D a fui par l'ouverture et ne trouve presque
        // aucun intérieur. On remplit alors chaque tranche horizontale : un anneau fermé dans la tranche devient plein.
        var surfCount = 0, solidCount = 0
        for i in 0..<solid.count { if surf[i] != 0 { surfCount += 1 }; if solid[i] { solidCount += 1 } }
        if solidCount < surfCount * 3 / 2 {
            progress?(0.55, L.t("Surface ouverte : remplissage par tranches", "Open surface: slice filling"))
            var solid2 = surf.map { $0 != 0 }
            var seen = [Bool](repeating: false, count: fx * fz)
            var stack = [Int32]()
            for y in 0..<fy {
                for i in 0..<(fx * fz) { seen[i] = false }
                func blocked(_ x: Int, _ z: Int) -> Bool {
                    let b = y * fz * fx
                    if surf[b + z * fx + x] != 0 { return true }
                    if x > 0 && surf[b + z * fx + x - 1] != 0 { return true }
                    if x < fx - 1 && surf[b + z * fx + x + 1] != 0 { return true }
                    if z > 0 && surf[b + (z - 1) * fx + x] != 0 { return true }
                    if z < fz - 1 && surf[b + (z + 1) * fx + x] != 0 { return true }
                    return false
                }
                stack.removeAll(keepingCapacity: true)
                func push(_ x: Int, _ z: Int) { let i = z * fx + x; if !seen[i] && !blocked(x, z) { seen[i] = true; stack.append(Int32(i)) } }
                for x in 0..<fx { push(x, 0); push(x, fz - 1) }
                for z in 0..<fz { push(0, z); push(fx - 1, z) }
                while let i32 = stack.popLast() {
                    let i = Int(i32), x = i % fx, z = i / fx
                    if x > 0 { push(x - 1, z) }; if x < fx - 1 { push(x + 1, z) }; if z > 0 { push(x, z - 1) }; if z < fz - 1 { push(x, z + 1) }
                }
                for z in 0..<fz { for x in 0..<fx where !seen[z * fx + x] { solid2[at(x, z, y)] = true } }
            }
            var c2 = 0
            for v in solid2 where v { c2 += 1 }
            if c2 > solidCount * 3 / 2 { solid = solid2 }
        }
        // 3. Cases de briques : masque 4 × 4 × 2 et décision plein/vide.
        progress?(0.70, L.t("Grille de briques", "Brick grid"))
        model.tmask = [UInt32](repeating: 0, count: cells)
        for l in 0..<nl { for z in 0..<nz { for x in 0..<nx {
            var mask: UInt32 = 0, n = 0, ns = 0
            for sy in 0..<2 { for sz in 0..<4 { for sx in 0..<4 {
                let iy = l * 2 + (1 - sy)            // sy = 0 : moitié haute
                let k = at(x * 4 + sx, z * 4 + sz, iy)
                if solid[k] { mask |= 1 << UInt32((sy * 4 + sz) * 4 + sx); n += 1 }
                if surf[k] != 0 { ns += 1 }
            } } }
            let i = (l * nz + z) * nx + x
            // une paroi fine (moins d'un quart de case) compte quand même : sinon une coque mince disparaît
            if n >= o.minSub || ns >= 5 { model.filled[i] = true; model.tmask[i] = n >= 30 ? 0xFFFF_FFFF : mask }
        } } }
        // 4. Couleurs : moyenne des échantillons de surface de la case, propagée vers l'intérieur.
        progress?(0.85, L.t("Couleurs", "Colours"))
        var have = [Bool](repeating: false, count: cells)
        for i in 0..<cells where cnt[i] > 0 {
            let c = cnt[i]
            let r8 = UInt8(max(0, min(255, sum[i * 3] / c))), g8 = UInt8(max(0, min(255, sum[i * 3 + 1] / c))), b8 = UInt8(max(0, min(255, sum[i * 3 + 2] / c)))
            model.rgb[i] = RGB8(r: r8, g: g8, b: b8)
            have[i] = model.filled[i]
        }
        // une case remplie mais sans échantillon (cœur du modèle, ou case voisine de la surface) prend la couleur de sa voisine la plus proche
        var queue = [Int](); queue.reserveCapacity(cells)
        for i in 0..<cells where have[i] { queue.append(i) }
        var head = 0
        while head < queue.count {
            let i = queue[head]; head += 1
            let x = i % nx, z = (i / nx) % nz, l = i / (nx * nz)
            for (dx, dz, dl) in [(1, 0, 0), (-1, 0, 0), (0, 1, 0), (0, -1, 0), (0, 0, 1), (0, 0, -1)] {
                let xx = x + dx, zz = z + dz, ll = l + dl
                guard xx >= 0, zz >= 0, ll >= 0, xx < nx, zz < nz, ll < nl else { continue }
                let j = (ll * nz + zz) * nx + xx
                if model.filled[j] && !have[j] { model.rgb[j] = model.rgb[i]; have[j] = true; queue.append(j) }
            }
        }
        // cases pleines isolées sans aucune couleur voisine : couleur par défaut
        for i in 0..<cells where model.filled[i] && !have[i] { model.rgb[i] = o.defaultColor }
        model.rgbPhoto = model.rgb
        model.rawFilled = model.filled
        if mesh.hasColor && o.colorClusters > 1 { Reconstructor.posterizeColors(&model, clusters: o.colorClusters, lightness: 1.0) }
        progress?(1, L.t("Terminé", "Done"))
        return model
    }
}
