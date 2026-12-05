import SceneKit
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
    private var groups: [Group] = []
    let stepCount: Int

    init(model: LegoModel, steps: [BuildStep], db: PartsDatabase) {
        stepCount = steps.count
        let nx = model.nx, nz = model.nz, nl = model.nl
        center = SCNVector3(CGFloat(nx) * 10, CGFloat(nl) * 4, CGFloat(nz) * 10)
        radius = max((CGFloat(nx * nx + nz * nz) * 100 + CGFloat(nl * nl) * 16).squareRoot() * 1.7 + 40, CGFloat(nl) * 4 * 3.4)
        scene.background.contents = NSColor(calibratedWhite: 0.13, alpha: 1)

        var occ = [Bool](repeating: false, count: nx * nz * nl)
        for p in model.pieces { for l in p.level..<p.top { for z in p.z..<(p.z + p.d) { for x in p.x..<(p.x + p.w) { occ[(l * nz + z) * nx + x] = true } } } }
        let stepOf = Dictionary(uniqueKeysWithValues: steps.flatMap { s in s.pieceIDs.map { ($0, s.index) } })
        var byKey: [String: (Int, Int, [PlacedPiece])] = [:]
        for p in model.pieces { let s = stepOf[p.id] ?? 0; let k = "\(s)|\(p.colorID)"; byKey[k, default: (s, p.colorID, [])].2.append(p) }
        let g: CGFloat = 0.25
        for (_, entry) in byKey {
            var mb = MeshBuilder()
            for p in entry.2 {
                let x0 = CGFloat(p.x) * 20 + g, x1 = CGFloat(p.x + p.w) * 20 - g
                let z0 = CGFloat(p.z) * 20 + g, z1 = CGFloat(p.z + p.d) * 20 - g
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
                m.lightingModel = .blinn
                m.diffuse.contents = NSColor(srgbRed: CGFloat(col.rgb.r) / 255, green: CGFloat(col.rgb.g) / 255, blue: CGFloat(col.rgb.b) / 255, alpha: 1)
                m.specular.contents = NSColor(white: 0.5, alpha: 1)
                m.shininess = 0.45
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
        // plaque de base
        let base = SCNBox(width: CGFloat(nx + 4) * 20, height: 6, length: CGFloat(nz + 4) * 20, chamferRadius: 1)
        base.firstMaterial?.diffuse.contents = NSColor(srgbRed: 0.30, green: 0.34, blue: 0.38, alpha: 1)
        let baseNode = SCNNode(geometry: base)
        baseNode.position = SCNVector3(center.x, -3, center.z)
        scene.rootNode.addChildNode(baseNode)

        let amb = SCNNode(); amb.light = SCNLight(); amb.light!.type = .ambient; amb.light!.intensity = 780
        amb.light!.color = NSColor(white: 1, alpha: 1)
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

    /// Place la caméra autour du modèle (azimut en degrés, 0 = position initiale).
    func orbit(azimuth: Double, elevation: Double = 0.25) {
        let a = azimuth * .pi / 180, r = Double(radius)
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

    func setLightBackground(_ light: Bool) {
        scene.background.contents = light ? NSColor(calibratedWhite: 0.96, alpha: 1) : NSColor(calibratedWhite: 0.13, alpha: 1)
    }

    func snapshot(size: CGSize) -> NSImage? {
        guard let dev = MTLCreateSystemDefaultDevice() else { return nil }
        let r = SCNRenderer(device: dev, options: nil)
        r.scene = scene
        r.pointOfView = cameraNode
        return r.snapshot(atTime: 0, with: size, antialiasingMode: .multisampling4X)
    }
}
