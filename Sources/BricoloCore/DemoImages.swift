import Foundation
import CoreGraphics

/// Photos d'exemple dessinées par le code (une petite fusée vue de face et de côté).
public enum DemoImages {
    /// Planche d'exemple : face, profil, dos côte à côte, avec une légende parasite.
    public static func rocketSheet() -> CGImage {
        let views = [rocket(side: false), rocket(side: true), rocket(side: false)]
        let w = 600 * 3, h = 900
        let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(CGColor(red: 0.96, green: 0.96, blue: 0.94, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        for (i, v) in views.enumerated() { ctx.draw(v, in: CGRect(x: i * 600, y: 0, width: 600, height: 900)) }
        return ctx.makeImage()!
    }

    public static func rocket(side: Bool) -> CGImage {
        let w = 600, h = 900
        let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(CGColor(red: 0.96, green: 0.96, blue: 0.94, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        func rgb(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat) -> CGColor { CGColor(red: r, green: g, blue: b, alpha: 1) }
        let half: CGFloat = side ? 70 : 95
        let cx: CGFloat = 300
        // ailerons
        ctx.setFillColor(rgb(0.95, 0.76, 0.05))
        if side {
            ctx.move(to: CGPoint(x: cx - half, y: 140)); ctx.addLine(to: CGPoint(x: cx - half - 70, y: 110))
            ctx.addLine(to: CGPoint(x: cx - half, y: 300)); ctx.fillPath()
        } else {
            ctx.move(to: CGPoint(x: cx - half, y: 140)); ctx.addLine(to: CGPoint(x: cx - half - 95, y: 110)); ctx.addLine(to: CGPoint(x: cx - half, y: 320)); ctx.fillPath()
            ctx.move(to: CGPoint(x: cx + half, y: 140)); ctx.addLine(to: CGPoint(x: cx + half + 95, y: 110)); ctx.addLine(to: CGPoint(x: cx + half, y: 320)); ctx.fillPath()
        }
        // corps
        ctx.setFillColor(rgb(0.80, 0.10, 0.08))
        ctx.fill(CGRect(x: cx - half, y: 140, width: half * 2, height: 520))
        // nez
        ctx.move(to: CGPoint(x: cx - half, y: 660)); ctx.addLine(to: CGPoint(x: cx + half, y: 660)); ctx.addLine(to: CGPoint(x: cx, y: 840)); ctx.fillPath()
        // bande blanche
        ctx.setFillColor(rgb(0.45, 0.70, 0.92))
        ctx.fill(CGRect(x: cx - half, y: 380, width: half * 2, height: 40))
        // hublot
        ctx.setFillColor(rgb(0.10, 0.35, 0.75))
        ctx.fillEllipse(in: CGRect(x: cx - 40, y: 500, width: 80, height: 80))
        // tuyère
        ctx.setFillColor(rgb(0.25, 0.25, 0.27))
        ctx.fill(CGRect(x: cx - 45, y: 110, width: 90, height: 40))
        return ctx.makeImage()!
    }
}
