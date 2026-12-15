import AppKit
// Usage : swift tools/make_icon.swift sortie.png
// Icône : une brique 2×3 en perspective isométrique, cadrée comme dans un viseur photo.
let size = 1024
let img = NSImage(size: NSSize(width: size, height: size))
img.lockFocus()
func col(_ r: Int, _ g: Int, _ b: Int, _ a: CGFloat = 1) -> NSColor { NSColor(srgbRed: CGFloat(r) / 255, green: CGFloat(g) / 255, blue: CGFloat(b) / 255, alpha: a) }

// fond
let bg = NSBezierPath(roundedRect: NSRect(x: 40, y: 40, width: 944, height: 944), xRadius: 215, yRadius: 215)
NSGradient(colors: [col(58, 78, 140), col(24, 32, 66)])!.draw(in: bg, angle: -75)
// viseur photo : quatre coins
col(255, 255, 255, 0.55).setStroke()
let m0: CGFloat = 150, L: CGFloat = 120
for (sx, sy) in [(1.0, 1.0), (-1.0, 1.0), (1.0, -1.0), (-1.0, -1.0)] as [(CGFloat, CGFloat)] {
    let cx = sx > 0 ? m0 : CGFloat(size) - m0, cy = sy > 0 ? m0 : CGFloat(size) - m0
    let p = NSBezierPath(); p.lineWidth = 22; p.lineCapStyle = .round; p.lineJoinStyle = .round
    p.move(to: NSPoint(x: cx + sx * L, y: cy)); p.line(to: NSPoint(x: cx, y: cy)); p.line(to: NSPoint(x: cx, y: cy + sy * L)); p.stroke()
}
// projection isométrique
let s: CGFloat = 150, ox: CGFloat = 448, oy: CGFloat = 605
func P(_ x: CGFloat, _ y: CGFloat, _ z: CGFloat) -> NSPoint { NSPoint(x: ox + (x - y) * 0.866 * s, y: oy - (x + y) * 0.5 * s + z * s) }
let w: CGFloat = 3, d: CGFloat = 2, h: CGFloat = 1.25
func poly(_ pts: [NSPoint], _ c: NSColor) { let p = NSBezierPath(); p.move(to: pts[0]); pts.dropFirst().forEach { p.line(to: $0) }; p.close(); c.setFill(); p.fill() }
// ombre portée
let sh = NSBezierPath(ovalIn: NSRect(x: 130, y: 225, width: 650, height: 180)); col(0, 0, 0, 0.28).setFill(); sh.fill()
let top = col(255, 106, 61), left = col(214, 70, 34), right = col(166, 48, 22)
poly([P(0, d, 0), P(w, d, 0), P(w, d, h), P(0, d, h)], left)
poly([P(w, 0, 0), P(w, d, 0), P(w, d, h), P(w, 0, h)], right)
poly([P(0, 0, h), P(w, 0, h), P(w, d, h), P(0, d, h)], top)
// reflet de l'arête avant
let edge = NSBezierPath(); edge.move(to: P(w, d, 0)); edge.line(to: P(w, d, h)); col(255, 190, 160, 0.55).setStroke(); edge.lineWidth = 5; edge.stroke()
// tenons, de l'arrière vers l'avant
let r: CGFloat = 0.32, sh2: CGFloat = 0.28
var studs = [(CGFloat, CGFloat)]()
for i in 0..<3 { for j in 0..<2 { studs.append((CGFloat(i) + 0.5, CGFloat(j) + 0.5)) } }
for (cx, cy) in studs.sorted(by: { $0.0 + $0.1 < $1.0 + $1.1 }) {
    let a = 1.2247 * r * s, b = 0.7071 * r * s
    let base = P(cx, cy, h), tp = P(cx, cy, h + sh2)
    let body = NSBezierPath(); body.move(to: NSPoint(x: base.x - a, y: base.y)); body.line(to: NSPoint(x: tp.x - a, y: tp.y)); body.line(to: NSPoint(x: tp.x + a, y: tp.y)); body.line(to: NSPoint(x: base.x + a, y: base.y)); body.close()
    col(205, 66, 32).setFill(); NSBezierPath(ovalIn: NSRect(x: base.x - a, y: base.y - b, width: 2 * a, height: 2 * b)).fill(); body.fill()
    let g = NSGradient(colors: [col(190, 58, 28), col(232, 92, 52), col(205, 66, 32)])!; g.draw(in: body, angle: 0)
    col(255, 132, 92).setFill(); NSBezierPath(ovalIn: NSRect(x: tp.x - a, y: tp.y - b, width: 2 * a, height: 2 * b)).fill()
}
img.unlockFocus()
let rep = NSBitmapImageRep(data: img.tiffRepresentation!)!
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
