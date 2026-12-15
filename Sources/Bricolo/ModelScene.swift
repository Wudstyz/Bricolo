import SceneKit
import simd
import AppKit
import BricoloCore

struct MeshBuilder {
    var verts: [SCNVector3] = []
    var norms: [SCNVector3] = []
    var idx: [Int32] = []

    mutating func quad(_ a: SCNVector3, _ b: SCNVector3, _ c: SCNVector3, _ d: SCNVector3, n: SCNVector3) {
        let base = Int32(verts.count)
        verts += [a, b, c, d]; norms += [n, n, n, n]
        idx += [base, base + 1, base + 2, base, base + 2, base + 3]
    }

    mutating func box(x0: CGFloat, y0: CGFloat, z0: CGFloat, x1: CGFloat, y1: CGFloat, z1: CGFloat) {
        func v(_ x: CGFloat, _ y: CGFloat, _ z: CGFloat) -> SCNVector3 { SCNVector3(x, y, z) }
        quad(v(x0, y1, z1), v(x1, y1, z1), v(x1, y1, z0), v(x0, y1, z0), n: v(0, 1, 0))
        quad(v(x0, y0, z1), v(x1, y0, z1), v(x1, y1, z1), v(x0, y1, z1), n: v(0, 0, 1))
        quad(v(x1, y0, z0), v(x0, y0, z0), v(x0, y1, z0), v(x1, y1, z0), n: v(0, 0, -1))
        quad(v(x1, y0, z1), v(x1, y0, z0), v(x1, y1, z0), v(x1, y1, z1), n: v(1, 0, 0))
        quad(v(x0, y0, z0), v(x0, y0, z1), v(x0, y1, z1), v(x0, y1, z0), n: v(-1, 0, 0))
    }

    mutating func stud(cx: CGFloat, y: CGFloat, cz: CGFloat, r: CGFloat = 6, h: CGFloat = 4, seg: Int = 10) {
        for i in 0..<seg {
            let a0 = CGFloat(i) / CGFloat(seg) * 2 * .pi, a1 = CGFloat(i + 1) / CGFloat(seg) * 2 * .pi
            let p0 = (cx + r * cos(a0), cz + r * sin(a0)), p1 = (cx + r * cos(a1), cz + r * sin(a1))
            let m = (a0 + a1) / 2
            quad(SCNVector3(p1.0, y, p1.1), SCNVector3(p0.0, y, p0.1), SCNVector3(p0.0, y + h, p0.1), SCNVector3(p1.0, y + h, p1.1),
                 n: SCNVector3(cos(m), 0, sin(m)))
            let base = Int32(verts.count)
            verts += [SCNVector3(cx, y + h, cz), SCNVector3(p1.0, y + h, p1.1), SCNVector3(p0.0, y + h, p0.1)]
            norms += [SCNVector3(0, 1, 0), SCNVector3(0, 1, 0), SCNVector3(0, 1, 0)]
            idx += [base, base + 1, base + 2]
        }
    }

    /// Face plane dont la normale est orientée à l'opposé de `inside`.
    mutating func poly(_ pts: [SCNVector3], inside: SCNVector3) {
        guard pts.count >= 3 else { return }
        let a = pts[0], b = pts[1], c = pts[2]
        var n = SCNVector3((b.y - a.y) * (c.z - a.z) - (b.z - a.z) * (c.y - a.y),
                           (b.z - a.z) * (c.x - a.x) - (b.x - a.x) * (c.z - a.z),
                           (b.x - a.x) * (c.y - a.y) - (b.y - a.y) * (c.x - a.x))
        let len = (n.x * n.x + n.y * n.y + n.z * n.z).squareRoot()
        guard len > 1e-9 else { return }
        n = SCNVector3(n.x / len, n.y / len, n.z / len)
        var cx: CGFloat = 0, cy: CGFloat = 0, cz: CGFloat = 0
        for p in pts { cx += p.x; cy += p.y; cz += p.z }
        let k = CGFloat(pts.count)
        let flip = n.x * (cx / k - inside.x) + n.y * (cy / k - inside.y) + n.z * (cz / k - inside.z) < 0
        let ordered = flip ? Array(pts.reversed()) : pts
        if flip { n = SCNVector3(-n.x, -n.y, -n.z) }
        let base = Int32(verts.count)
        verts += ordered; norms += Array(repeating: n, count: ordered.count)
        for i in 1..<(ordered.count - 1) { idx += [base, base + Int32(i), base + Int32(i + 1)] }
    }

    /// Pièce de forme : triangles LDraw de la pièce, tournés d'un quart de tour `rot`, posés au centre (X, Z) de son empreinte
    /// avec son plan de dessus à la hauteur `topY`. L'axe y de LDraw pointe vers le bas, celui de la scène vers le haut : le miroir
    /// inverse l'enroulement des triangles, on permute donc deux sommets pour garder les normales vers l'extérieur.
    mutating func shapeMesh(_ sh: ShapeDef, rot: Int, X: CGFloat, topY: CGFloat, Z: CGFloat) {
        let R = ShapeDef.matrix(rot).map { CGFloat($0) }
        let m = sh.mesh
        var i = 0
        while i + 9 <= m.count {
            func v(_ k: Int) -> SCNVector3 {
                let x = CGFloat(m[i + 3 * k]), y = CGFloat(m[i + 3 * k + 1]), z = CGFloat(m[i + 3 * k + 2])
                return SCNVector3(X + R[0] * x + R[1] * y + R[2] * z, topY - (R[3] * x + R[4] * y + R[5] * z), Z + R[6] * x + R[7] * y + R[8] * z)
            }
            let a = v(0), b = v(2), c = v(1)
            i += 9
            let e1 = SCNVector3(b.x - a.x, b.y - a.y, b.z - a.z), e2 = SCNVector3(c.x - a.x, c.y - a.y, c.z - a.z)
            var n = SCNVector3(e1.y * e2.z - e1.z * e2.y, e1.z * e2.x - e1.x * e2.z, e1.x * e2.y - e1.y * e2.x)
            let len = (n.x * n.x + n.y * n.y + n.z * n.z).squareRoot()
            guard len > 1e-9 else { continue }
            n = SCNVector3(n.x / len, n.y / len, n.z / len)
            let base = Int32(verts.count)
            verts += [a, b, c]; norms += [n, n, n]
            idx += [base, base + 1, base + 2]
        }
    }

    func geometry() -> SCNGeometry? {
        guard !verts.isEmpty else { return nil }
        let g = SCNGeometry(sources: [SCNGeometrySource(vertices: verts), SCNGeometrySource(normals: norms)],
                            elements: [SCNGeometryElement(indices: idx, primitiveType: .triangles)])
        return g
    }
}

enum LayerDisplay { case all, cumulative, currentOnly }

/// Scène 3D du modèle : un nœud par (étape, couleur) pour pouvoir montrer le modèle couche par couche.
final class ModelScene {
    let scene = SCNScene()
    let cameraNode = SCNNode()
    let center: SCNVector3
    let radius: CGFloat
    private struct Group { let step: Int; let node: SCNNode; let normal: SCNMaterial; let lit: SCNMaterial }
    var restBackground: CGFloat = 0.13
    private var groups: [Group] = []
    let stepCount: Int

    /// Vue du volume détecté par le réseau 3D (avant les briques) : la peau brute, colorée par la case du modèle qui la contient.
    init(volume m: VoxelModel, neutral: Bool = false) {
        stepCount = 0
        let nx = m.nx, nz = m.nz, nl = m.nl
        center = SCNVector3(CGFloat(nx) * 10, CGFloat(nl) * 4, CGFloat(nz) * 10)
        radius = max((CGFloat(nx * nx + nz * nz) * 100 + CGFloat(nl * nl) * 16).squareRoot() * 1.7 + 40, CGFloat(nl) * 4 * 3.4)
        scene.background.contents = NSColor(calibratedWhite: 0.13, alpha: 1)
        var mb = MeshBuilder()
        let sx = CGFloat(m.shellBlockMM) / 8 * 20 / 2, sy = CGFloat(m.shellBlockMM) / 3.2 * 8 / 2
        var perColor = [Int: MeshBuilder](), colorOf = [Int: RGB8]()
        for i in stride(from: 0, to: m.shell.count, by: 3) {
            let u = m.shell[i], v = m.shell[i + 1], w = m.shell[i + 2]
            let cx = CGFloat(u) * 20, cy = CGFloat(v) * 8, cz = CGFloat(w) * 20
            // couleur : case pleine la plus proche (la peau est à cheval entre deux cases)
            var c = RGB8(r: 150, g: 150, b: 150)
            let ix = Int(u), iz = Int(w), l = Int(v)
            if neutral { c = RGB8(r: 196, g: 200, b: 206) } else {
            search: for r in 0...1 { for dl in -r...r { for dz in -r...r { for dx in -r...r {
                if m.isFilled(ix + dx, iz + dz, l + dl) { c = m.rgb[m.idx(ix + dx, iz + dz, l + dl)]; break search }
            } } } } }
            let key = Int(c.r >> 3) << 10 | Int(c.g >> 3) << 5 | Int(c.b >> 3)
            colorOf[key] = c
            perColor[key, default: MeshBuilder()].box(x0: cx - sx, y0: cy - sy, z0: cz - sx, x1: cx + sx, y1: cy + sy, z1: cz + sx)
        }
        _ = mb
        for (key, b) in perColor {
            guard let geo = b.geometry(), let c = colorOf[key] else { continue }
            let mat = SCNMaterial(); mat.lightingModel = .blinn
            mat.diffuse.contents = NSColor(srgbRed: CGFloat(c.r) / 255, green: CGFloat(c.g) / 255, blue: CGFloat(c.b) / 255, alpha: 1)
            mat.specular.contents = NSColor(white: 0.2, alpha: 1)
            geo.materials = [mat]
            scene.rootNode.addChildNode(SCNNode(geometry: geo))
        }
        let amb = SCNNode(); amb.light = SCNLight(); amb.light!.type = .ambient; amb.light!.intensity = 780
        scene.rootNode.addChildNode(amb)
        let sun = SCNNode(); sun.light = SCNLight(); sun.light!.type = .directional; sun.light!.intensity = 1100
        sun.eulerAngles = SCNVector3(-0.9, 0.7, 0)
        scene.rootNode.addChildNode(sun)
        let fill = SCNNode(); fill.light = SCNLight(); fill.light!.type = .directional; fill.light!.intensity = 500
        fill.eulerAngles = SCNVector3(-0.3, -2.4, 0)
        scene.rootNode.addChildNode(fill)
        let cam = SCNCamera(); cam.zNear = 1; cam.zFar = 20000; cam.fieldOfView = 40
        cameraNode.camera = cam
        resetCamera()
        scene.rootNode.addChildNode(cameraNode)
    }

    /// Volume corrigé : les cases pleines (surface seulement) telles qu'elles partent vers la conversion en briques, après comblement,
    /// symétrie et couleurs. Sert à voir si un défaut des briques vient déjà de ce volume.
    enum VoxelColors { case neutral, photo, families, rawCells }
    init(voxels m: VoxelModel, colors mode: VoxelColors = .families) {
        stepCount = 0
        let nx = m.nx, nz = m.nz, nl = m.nl
        center = SCNVector3(CGFloat(nx) * 10, CGFloat(nl) * 4, CGFloat(nz) * 10)
        radius = max((CGFloat(nx * nx + nz * nz) * 100 + CGFloat(nl * nl) * 16).squareRoot() * 1.7 + 40, CGFloat(nl) * 4 * 3.4)
        scene.background.contents = NSColor(calibratedWhite: 0.13, alpha: 1)
        var perColor = [Int: MeshBuilder](), colorOf = [Int: RGB8]()
        let src: [Bool] = (mode == .rawCells && m.rawFilled.count == m.filled.count) ? m.rawFilled : m.filled
        func on(_ x: Int, _ z: Int, _ l: Int) -> Bool { x >= 0 && z >= 0 && l >= 0 && x < nx && z < nz && l < nl && src[(l * nz + z) * nx + x] }
        for l in 0..<nl { for z in 0..<nz { for x in 0..<nx where src[(l * nz + z) * nx + x] {
            let open = !on(x - 1, z, l) || !on(x + 1, z, l) || !on(x, z - 1, l) || !on(x, z + 1, l) || !on(x, z, l - 1) || !on(x, z, l + 1)
            guard open else { continue }
            let c: RGB8 = (mode == .neutral || mode == .rawCells) ? RGB8(r: 196, g: 200, b: 206) : (mode == .photo && m.rgbPhoto.count == m.rgb.count ? m.rgbPhoto[m.idx(x, z, l)] : m.rgb[m.idx(x, z, l)])
            let key = Int(c.r >> 3) << 10 | Int(c.g >> 3) << 5 | Int(c.b >> 3)
            colorOf[key] = c
            let x0 = CGFloat(x) * 20, y0 = CGFloat(l) * 8, z0 = CGFloat(z) * 20
            perColor[key, default: MeshBuilder()].box(x0: x0, y0: y0, z0: z0, x1: x0 + 20, y1: y0 + 8, z1: z0 + 20)
        } } }
        for (key, b) in perColor {
            guard let geo = b.geometry(), let c = colorOf[key] else { continue }
            let mat = SCNMaterial(); mat.lightingModel = .blinn
            mat.diffuse.contents = NSColor(srgbRed: CGFloat(c.r) / 255, green: CGFloat(c.g) / 255, blue: CGFloat(c.b) / 255, alpha: 1)
            mat.specular.contents = NSColor(white: 0.2, alpha: 1)
            geo.materials = [mat]
            scene.rootNode.addChildNode(SCNNode(geometry: geo))
        }
        let amb = SCNNode(); amb.light = SCNLight(); amb.light!.type = .ambient; amb.light!.intensity = 780
        scene.rootNode.addChildNode(amb)
        let sun = SCNNode(); sun.light = SCNLight(); sun.light!.type = .directional; sun.light!.intensity = 1100
        sun.eulerAngles = SCNVector3(-0.9, 0.7, 0)
        scene.rootNode.addChildNode(sun)
        let fill = SCNNode(); fill.light = SCNLight(); fill.light!.type = .directional; fill.light!.intensity = 500
        fill.eulerAngles = SCNVector3(-0.3, -2.4, 0)
        scene.rootNode.addChildNode(fill)
        let cam = SCNCamera(); cam.zNear = 1; cam.zFar = 20000; cam.fieldOfView = 40
        cameraNode.camera = cam
        resetCamera()
        scene.rootNode.addChildNode(cameraNode)
    }

    /// Aperçu du maillage 3D importé, dans le même repère que la grille de briques (2,5 unités par mm), avec ses couleurs.
    init(meshPreview mesh: Mesh, options o: MeshVoxelOptions) {
        stepCount = 0
        var lo = SIMD3<Float>(repeating: .infinity), hi = SIMD3<Float>(repeating: -.infinity)
        for p in mesh.pos { let q = MeshImport.map(p, o); lo = pointwiseMin(lo, q); hi = pointwiseMax(hi, q) }
        let ext = hi - lo
        let s = Float(o.studs) * 8 / max(ext.x, ext.y, 1e-6)
        let k = s * 2.5
        center = SCNVector3(CGFloat(ext.x * k) / 2, CGFloat(ext.z * k) / 2, CGFloat(ext.y * k) / 2)
        let diag = CGFloat((ext.x * ext.x + ext.y * ext.y + ext.z * ext.z).squareRoot() * k)
        radius = max(diag * 1.7, 90)
        scene.background.contents = NSColor(calibratedWhite: 0.93, alpha: 1); restBackground = 0.93
        let step = max(1, mesh.triangleCount / 300_000)
        var verts = [SCNVector3](), norms = [SCNVector3](), cols = [Float](), idx = [Int32]()
        for t in stride(from: 0, to: mesh.triangleCount, by: step) {
            var p = [SIMD3<Float>]()
            for c in 0..<3 { let q = MeshImport.map(mesh.pos[t * 3 + c], o) - lo; p.append(SIMD3(q.x * k, q.z * k, q.y * k)) }
            var n = simd_cross(p[1] - p[0], p[2] - p[0]); let len = simd_length(n); if len < 1e-9 { continue }; n /= len
            // l'axe vertical de la grille pointe vers le haut et z est inversé par rapport au fichier : on garde l'enroulement du fichier
            let base = Int32(verts.count)
            for c in 0..<3 {
                verts.append(SCNVector3(CGFloat(p[c].x), CGFloat(p[c].y), CGFloat(p[c].z)))
                norms.append(SCNVector3(CGFloat(n.x), CGFloat(n.y), CGFloat(n.z)))
                let bw: (Float, Float, Float) = c == 0 ? (1, 0, 0) : (c == 1 ? (0, 1, 0) : (0, 0, 1))
                let col = MeshImport.color(mesh, tri: t, u: bw.0, v: bw.1, w: bw.2, fallback: o.defaultColor)
                cols += [Float(col.r) / 255, Float(col.g) / 255, Float(col.b) / 255, 1]
            }
            idx += [base, base + 1, base + 2]
        }
        if !verts.isEmpty {
            let colSrc = SCNGeometrySource(data: cols.withUnsafeBufferPointer { Data(buffer: $0) }, semantic: .color, vectorCount: verts.count, usesFloatComponents: true,
                                           componentsPerVector: 4, bytesPerComponent: 4, dataOffset: 0, dataStride: 16)
            let geo = SCNGeometry(sources: [SCNGeometrySource(vertices: verts), SCNGeometrySource(normals: norms), colSrc],
                                  elements: [SCNGeometryElement(indices: idx, primitiveType: .triangles)])
            let m = SCNMaterial(); m.lightingModel = .blinn; m.diffuse.contents = NSColor.white; m.specular.contents = NSColor(white: 0.15, alpha: 1); m.isDoubleSided = true
            geo.materials = [m]
            scene.rootNode.addChildNode(SCNNode(geometry: geo))
        }
        scene.lightingEnvironment.contents = ModelScene.studioEnvironment(); scene.lightingEnvironment.intensity = 0.7
        let sun = SCNNode(); sun.light = SCNLight(); sun.light!.type = .directional; sun.light!.intensity = 1100
        sun.eulerAngles = SCNVector3(-0.95, 0.65, 0); scene.rootNode.addChildNode(sun)
        let fill = SCNNode(); fill.light = SCNLight(); fill.light!.type = .directional; fill.light!.intensity = 400
        fill.eulerAngles = SCNVector3(-0.3, -2.4, 0); scene.rootNode.addChildNode(fill)
        let cam = SCNCamera(); cam.zNear = 1; cam.zFar = 20000; cam.fieldOfView = 40
        cameraNode.camera = cam
        resetCamera()
        scene.rootNode.addChildNode(cameraNode)
    }

    init(model: LegoModel, steps: [BuildStep], db: PartsDatabase) {
        stepCount = steps.count
        let nx = model.nx, nz = model.nz, nl = model.nl
        center = SCNVector3(CGFloat(nx) * 10, CGFloat(nl) * 4, CGFloat(nz) * 10)
        radius = max((CGFloat(nx * nx + nz * nz) * 100 + CGFloat(nl * nl) * 16).squareRoot() * 1.7 + 40, CGFloat(nl) * 4 * 3.4)
        scene.background.contents = NSColor(calibratedWhite: 0.93, alpha: 1); restBackground = 0.93

        var occ = [Bool](repeating: false, count: nx * nz * nl)
        for p in model.pieces { for l in p.level..<p.top { for z in p.z..<(p.z + p.d) { for x in p.x..<(p.x + p.w) { occ[(l * nz + z) * nx + x] = true } } } }
        let stepOf = Dictionary(uniqueKeysWithValues: steps.flatMap { s in s.pieceIDs.map { ($0, s.index) } })
        var byKey: [String: (Int, Int, [PlacedPiece])] = [:]
        for p in model.pieces { let s = stepOf[p.id] ?? 0; let k = "\(s)|\(p.colorID)"; byKey[k, default: (s, p.colorID, [])].2.append(p) }
        let g: CGFloat = 0.8
        for (_, entry) in byKey {
            var mb = MeshBuilder()
            for p in entry.2 {
                let x0 = CGFloat(p.x) * 20 + g, x1 = CGFloat(p.x + p.w) * 20 - g
                let z0 = CGFloat(p.z) * 20 + g, z1 = CGFloat(p.z + p.d) * 20 - g
                if p.rot >= 0, let sh = db.shapeByRef[p.ref] {
                    mb.shapeMesh(sh, rot: p.rot, X: (CGFloat(p.x) + CGFloat(p.w) / 2) * 20, topY: CGFloat(p.top) * 8, Z: (CGFloat(p.z) + CGFloat(p.d) / 2) * 20)
                    continue
                }
                mb.box(x0: x0, y0: CGFloat(p.level) * 8, z0: z0, x1: x1, y1: CGFloat(p.top) * 8, z1: z1)
                if p.top < nl || true {
                    for z in p.z..<(p.z + p.d) { for x in p.x..<(p.x + p.w) {
                        if p.top >= nl || !occ[(p.top * nz + z) * nx + x] {
                            mb.stud(cx: CGFloat(x) * 20 + 10, y: CGFloat(p.top) * 8, cz: CGFloat(z) * 20 + 10)
                        }
                    } }
                }
            }
            guard let geo = mb.geometry(), let col = db.colors[entry.1] else { continue }
            func mat(lit: Bool) -> SCNMaterial {
                let m = SCNMaterial()
                // Plastique ABS brillant : matériau physique + éclairage d'ambiance, pas un aplat.
                m.lightingModel = .physicallyBased
                m.diffuse.contents = NSColor(srgbRed: CGFloat(col.rgb.r) / 255, green: CGFloat(col.rgb.g) / 255, blue: CGFloat(col.rgb.b) / 255, alpha: 1)
                m.roughness.contents = 0.30
                m.metalness.contents = 0.0
                m.isDoubleSided = true
                if lit { m.emission.contents = NSColor(white: 0.30, alpha: 1) }
                return m
            }
            let normal = mat(lit: false), lit = mat(lit: true)
            geo.materials = [normal]
            let node = SCNNode(geometry: geo)
            scene.rootNode.addChildNode(node)
            groups.append(Group(step: entry.0, node: node, normal: normal, lit: lit))
        }
        // plaque de base : seulement si l'utilisateur veut un modèle posé
        if model.grounded {
            let base = SCNBox(width: CGFloat(nx + 4) * 20, height: 6, length: CGFloat(nz + 4) * 20, chamferRadius: 1)
            base.firstMaterial?.diffuse.contents = NSColor(srgbRed: 0.30, green: 0.34, blue: 0.38, alpha: 1)
            let baseNode = SCNNode(geometry: base)
            baseNode.position = SCNVector3(center.x, -3, center.z)
            scene.rootNode.addChildNode(baseNode)
        }

        // Éclairage de studio : ciel dégradé (reflets et lumière douce), un soleil qui projette des ombres douces, un contre-jour léger.
        scene.lightingEnvironment.contents = ModelScene.studioEnvironment()
        scene.lightingEnvironment.intensity = 0.7
        let sun = SCNNode(); sun.light = SCNLight(); sun.light!.type = .directional; sun.light!.intensity = 1500
        sun.eulerAngles = SCNVector3(-0.95, 0.65, 0)
        sun.light!.castsShadow = true
        sun.light!.shadowMode = .deferred
        sun.light!.shadowRadius = 7
        sun.light!.shadowSampleCount = 12
        sun.light!.shadowColor = NSColor(white: 0, alpha: 0.38)
        sun.light!.shadowMapSize = CGSize(width: 4096, height: 4096)
        sun.light!.automaticallyAdjustsShadowProjection = true
        scene.rootNode.addChildNode(sun)
        let fill = SCNNode(); fill.light = SCNLight(); fill.light!.type = .directional; fill.light!.intensity = 260
        fill.eulerAngles = SCNVector3(-0.3, -2.4, 0)
        scene.rootNode.addChildNode(fill)
        // Sol invisible qui ne reçoit que l'ombre portée, comme sur les rendus de notices.
        let floor = SCNFloor(); floor.reflectivity = 0
        let fm = SCNMaterial(); fm.lightingModel = .shadowOnly; floor.materials = [fm]
        let floorNode = SCNNode(geometry: floor); floorNode.position = SCNVector3(0, -0.5, 0)
        scene.rootNode.addChildNode(floorNode)

        let cam = SCNCamera(); cam.zNear = 1; cam.zFar = 20000; cam.fieldOfView = 40
        cam.screenSpaceAmbientOcclusionIntensity = 2.4
        cam.screenSpaceAmbientOcclusionRadius = 14
        cam.screenSpaceAmbientOcclusionBias = 0.03
        cameraNode.camera = cam
        resetCamera()
        scene.rootNode.addChildNode(cameraNode)
    }

    /// Place la caméra autour du modèle (azimut en degrés, 0 = position initiale).
    func orbit(azimuth: Double, elevation: Double = 0.25) {
        let a = azimuth * .pi / 180, r = Double(radius) * 1.6 * (Double(ProcessInfo.processInfo.environment["BRICOLO_ZOOM"] ?? "") ?? 1)
        cameraNode.position = SCNVector3(center.x + CGFloat(sin(a) * r), center.y + CGFloat(elevation * r), center.z + CGFloat(cos(a) * r))
        cameraNode.look(at: center)
    }

    func resetCamera() {
        cameraNode.position = SCNVector3(center.x + radius * 0.25, center.y + radius * 0.25, center.z + radius * 1.0)
        cameraNode.look(at: center)
    }

    /// Montre les couches jusqu'à `step` (comprise) ; la couche courante est éclairée.
    func apply(step: Int, display: LayerDisplay, highlight: Bool) {
        for g in groups {
            switch display {
            case .all: g.node.isHidden = false; g.node.geometry?.materials = [g.normal]
            case .cumulative: g.node.isHidden = g.step > step; g.node.geometry?.materials = [(highlight && g.step == step) ? g.lit : g.normal]
            case .currentOnly: g.node.isHidden = g.step != step; g.node.geometry?.materials = [highlight ? g.lit : g.normal]
            }
        }
    }

    /// Cadre la caméra sur la partie construite jusqu'à `topLevel` (en plaques).
    func frame(topLevel: Int?) {
        guard let t = topLevel else { resetCamera(); return }
        let h = CGFloat(t) * 8
        let tgt = SCNVector3(center.x, h * 0.5, center.z)
        let halfW = center.x, halfD = center.z
        let r = max((halfW * halfW + halfD * halfD + (h / 2) * (h / 2)).squareRoot() * 1.7 + 40, h / 2 * 3.4)
        cameraNode.position = SCNVector3(tgt.x + r * 0.5, tgt.y + r * 0.4, tgt.z + r * 1.0)
        cameraNode.look(at: tgt)
    }

    /// Dégradé de ciel sur fond clair, utilisé comme lumière d'ambiance et comme reflet sur le plastique.
    static func studioEnvironment() -> NSImage {
        let w = 256, h = 128
        let img = NSImage(size: NSSize(width: w, height: h))
        img.lockFocus()
        NSGradient(colors: [NSColor(white: 0.55, alpha: 1), NSColor(white: 0.82, alpha: 1), NSColor(white: 1.0, alpha: 1)], atLocations: [0, 0.45, 1], colorSpace: .genericGray)?
            .draw(in: NSRect(x: 0, y: 0, width: w, height: h), angle: 90)
        img.unlockFocus()
        return img
    }

    func setLightBackground(_ light: Bool) {
        scene.background.contents = light ? NSColor(calibratedWhite: 0.96, alpha: 1) : NSColor(calibratedWhite: restBackground, alpha: 1)
    }

    func snapshot(size: CGSize) -> NSImage? {
        guard let dev = MTLCreateSystemDefaultDevice() else { return nil }
        let r = SCNRenderer(device: dev, options: nil)
        r.scene = scene
        r.pointOfView = cameraNode
        return r.snapshot(atTime: 0, with: size, antialiasingMode: .multisampling4X)
    }
}
