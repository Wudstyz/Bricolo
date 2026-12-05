import AppKit
// Usage : swift tools/make_icon.swift sortie.png
let size = 1024
let img = NSImage(size: NSSize(width: size, height: size))
img.lockFocus()
let bg = NSBezierPath(roundedRect: NSRect(x: 40, y: 40, width: 944, height: 944), xRadius: 210, yRadius: 210)
NSGradient(colors: [NSColor(red: 0.98, green: 0.42, blue: 0.16, alpha: 1), NSColor(red: 0.80, green: 0.16, blue: 0.10, alpha: 1)])!.draw(in: bg, angle: -90)
// brique 2x2 vue en perspective
func face(_ pts: [NSPoint], _ c: NSColor) { let p = NSBezierPath(); p.move(to: pts[0]); pts.dropFirst().forEach { p.line(to: $0) }; p.close(); c.setFill(); p.fill() }
let top = [NSPoint(x: 512, y: 760), NSPoint(x: 800, y: 620), NSPoint(x: 512, y: 480), NSPoint(x: 224, y: 620)]
face([top[3], top[2], NSPoint(x: 512, y: 300), NSPoint(x: 224, y: 440)], NSColor(red: 0.96, green: 0.78, blue: 0.10, alpha: 1))
face([top[2], top[1], NSPoint(x: 800, y: 440), NSPoint(x: 512, y: 300)], NSColor(red: 0.82, green: 0.62, blue: 0.05, alpha: 1))
face(top, NSColor(red: 1.0, green: 0.86, blue: 0.25, alpha: 1))
for (cx, cy) in [(512.0, 650.0), (400.0, 600.0), (624.0, 600.0), (512.0, 550.0)] {
    let e = NSBezierPath(ovalIn: NSRect(x: cx - 62, y: cy - 34, width: 124, height: 68))
    NSColor(red: 0.82, green: 0.62, blue: 0.05, alpha: 1).setFill(); e.fill()
    let t = NSBezierPath(ovalIn: NSRect(x: cx - 62, y: cy - 6, width: 124, height: 68))
    NSColor(red: 1.0, green: 0.9, blue: 0.38, alpha: 1).setFill(); t.fill()
}
img.unlockFocus()
let rep = NSBitmapImageRep(data: img.tiffRepresentation!)!
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
