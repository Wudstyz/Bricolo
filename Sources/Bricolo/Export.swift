import SwiftUI
import AppKit
import PDFKit
import BricoloCore

@MainActor
enum ExportActions {
    static func save(name: String, ext: String, _ write: (URL) throws -> Void) {
        let p = NSSavePanel(); p.nameFieldStringValue = name; p.allowedContentTypes = [.init(filenameExtension: ext) ?? .data]
        guard p.runModal() == .OK, let u = p.url else { return }
        do { try write(u) } catch { NSAlert(error: error).runModal() }
    }
    static func ldraw(_ m: AppModel) {
        guard let r = m.result, let db = m.db else { return }
        save(name: "bricolo.ldr", ext: "ldr") { try Exporter.ldraw(model: r, steps: m.steps, db: db, title: "Bricolo").write(to: $0, atomically: true, encoding: .utf8) }
    }
    static func csv(_ m: AppModel) {
        save(name: "pieces.csv", ext: "csv") { try Exporter.csv(parts: m.parts).write(to: $0, atomically: true, encoding: .utf8) }
    }
    static func pdf(_ m: AppModel) {
        guard let r = m.result, let scene = m.scene, m.db != nil else { return }
        save(name: "bricolo-manuel.pdf", ext: "pdf") { url in
            ManualPDF.write(to: url, model: r, steps: m.steps, parts: m.parts, scene: scene, db: m.db!, steps_: m.steps, partsOf: { Manual.partsList(for: r, db: m.db!, only: $0) })
        }
    }
}

enum ManualPDF {
    static func write(to url: URL, model: LegoModel, steps: [BuildStep], parts: [PartLine], scene: ModelScene, db: PartsDatabase,
                      steps_: [BuildStep], partsOf: ([Int]) -> [PartLine]) {
        let page = CGRect(x: 0, y: 0, width: 595, height: 842)
        var box = page
        guard let ctx = CGContext(url as CFURL, mediaBox: &box, nil) else { return }
        func text(_ s: String, _ x: CGFloat, _ y: CGFloat, size: CGFloat, bold: Bool = false, color: NSColor = .black, width: CGFloat = 500) {
            let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: size, weight: bold ? .bold : .regular), .foregroundColor: color]
            NSAttributedString(string: s, attributes: attrs).draw(in: CGRect(x: x, y: y - size * 1.3, width: width, height: size * 1.4))
        }
        func begin() { ctx.beginPDFPage(nil); NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false) }
        func end() { ctx.endPDFPage() }
        func draw(_ img: NSImage?, in r: CGRect) {
            guard let img, let cg = img.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return }
            ctx.draw(cg, in: r)
        }
        scene.setLightBackground(true)
        defer { scene.setLightBackground(false); scene.resetCamera(); scene.apply(step: 0, display: .all, highlight: false) }
        // couverture
        scene.resetCamera()
        scene.apply(step: 0, display: .all, highlight: false)
        begin()
        text("Bricolo", 50, 790, size: 34, bold: true)
        text(L.t("Plan de construction", "Building instructions"), 50, 750, size: 16, color: .darkGray)
        draw(scene.snapshot(size: CGSize(width: 1000, height: 800)), in: CGRect(x: 47, y: 300, width: 500, height: 400))
        text(L.t("\(model.pieces.count) pièces · \(parts.count) références · \(steps.count) étapes", "\(model.pieces.count) pieces · \(parts.count) references · \(steps.count) steps"), 50, 270, size: 14)
        text(L.t("Taille : \(model.nx) × \(model.nz) tenons, \(String(format: "%.1f", Double(model.nl) * 0.32)) cm de haut", "Size: \(model.nx) × \(model.nz) studs, \(String(format: "%.1f", Double(model.nl) * 0.32)) cm tall"), 50, 245, size: 14)
        text(L.t("Solidité estimée \(model.report.score) % · joints décalés \(model.report.jointStagger) %", "Estimated sturdiness \(model.report.score) % · staggered joints \(model.report.jointStagger) %"), 50, 220, size: 12, color: .darkGray)
        text("Données : bibliothèque LDraw (CC BY 4.0) et base Rebrickable.", 50, 60, size: 9, color: .gray, width: 500)
        end()
        // liste des pièces
        var y: CGFloat = 800, first = true
        func newPartsPage() { begin(); text(L.t("Liste des pièces", "Parts list"), 50, 800, size: 22, bold: true); y = 750 }
        newPartsPage(); first = false
        for p in parts {
            if y < 70 { end(); newPartsPage() }
            ctx.setFillColor(CGColor(red: CGFloat(p.rgb.r) / 255, green: CGFloat(p.rgb.g) / 255, blue: CGFloat(p.rgb.b) / 255, alpha: 1))
            ctx.fill(CGRect(x: 50, y: y - 14, width: 16, height: 16))
            text("\(p.quantity)×", 74, y, size: 11, bold: true, width: 40)
            text("\(p.name) — \(p.colorName)", 115, y, size: 11, width: 330)
            text("\(p.ref)" + (p.elementID.isEmpty ? "" : " · #\(p.elementID)"), 450, y, size: 9, color: .gray, width: 120)
            y -= 22
        }
        _ = first
        end()
        // étapes : 2 colonnes × 3 lignes
        let cw: CGFloat = 250, ch: CGFloat = 245
        for (i, s) in steps.enumerated() {
            let slot = i % 6
            if slot == 0 { begin() }
            let col = slot % 2, row = slot / 2
            let ox = 40 + CGFloat(col) * (cw + 20), oy = 800 - CGFloat(row + 1) * (ch + 10)
            scene.apply(step: s.index, display: .cumulative, highlight: true)
            scene.frame(topLevel: s.maxLevel)
            draw(scene.snapshot(size: CGSize(width: 500, height: 360)), in: CGRect(x: ox, y: oy + 45, width: cw, height: 180))
            ctx.setStrokeColor(CGColor(gray: 0.8, alpha: 1)); ctx.stroke(CGRect(x: ox, y: oy + 45, width: cw, height: 180))
            text(L.t("Étape \(s.index + 1)", "Step \(s.index + 1)"), ox, oy + 242, size: 13, bold: true, width: 120)
            let list = partsOf(s.pieceIDs).prefix(10).map { "\($0.quantity)× \($0.name) (\($0.colorName))" }.joined(separator: " · ")
            NSAttributedString(string: list, attributes: [.font: NSFont.systemFont(ofSize: 7.5), .foregroundColor: NSColor.darkGray])
                .draw(in: CGRect(x: ox, y: oy + 2, width: cw, height: 40))
            if slot == 5 || i == steps.count - 1 { end() }
        }
        ctx.closePDF()
    }
}
