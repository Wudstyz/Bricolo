import Foundation

public struct RGB8: Hashable, Sendable {
    public var r: UInt8, g: UInt8, b: UInt8
    public init(r: UInt8, g: UInt8, b: UInt8) { self.r = r; self.g = g; self.b = b }
    public init?(hex: String) {
        guard hex.count == 6, let v = UInt32(hex, radix: 16) else { return nil }
        self.init(r: UInt8((v >> 16) & 255), g: UInt8((v >> 8) & 255), b: UInt8(v & 255))
    }
    public var packed: Int { Int(r) << 16 | Int(g) << 8 | Int(b) }
    public var lab: Lab { Lab(r: Double(r), g: Double(g), b: Double(b)) }
}

public struct Lab: Sendable {
    public var l: Double, a: Double, b: Double
    public init(l: Double, a: Double, b: Double) { self.l = l; self.a = a; self.b = b }
    public init(r: Double, g: Double, b: Double) {
        func lin(_ c: Double) -> Double {
            let v = c / 255
            return v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4)
        }
        let R = lin(r), G = lin(g), B = lin(b)
        let x = (0.4124564 * R + 0.3575761 * G + 0.1804375 * B) / 0.95047
        let y = 0.2126729 * R + 0.7151522 * G + 0.0721750 * B
        let z = (0.0193339 * R + 0.1191920 * G + 0.9503041 * B) / 1.08883
        func f(_ t: Double) -> Double { t > 0.008856 ? cbrt(t) : 7.787 * t + 16.0 / 116.0 }
        let fx = f(x), fy = f(y), fz = f(z)
        self.init(l: 116 * fy - 16, a: 500 * (fx - fy), b: 200 * (fy - fz))
    }
    /// Distance qui pèse moins la luminosité : on préfère garder la teinte et la saturation
    /// plutôt que de tomber sur un gris de même clarté.
    public func perceptual(_ o: Lab) -> Double {
        let dl = l - o.l, da = a - o.a, db = b - o.b
        return Lab.lightnessWeight * dl * dl + da * da + db * db
    }
    /// Poids de la clarté dans la distance : une ombre est de la lumière en moins, pas une autre couleur ; la teinte prime (BRICOLO_LWP, 1,5 = ancien réglage).
    public static let lightnessWeight: Double = Double(ProcessInfo.processInfo.environment["BRICOLO_LWP"] ?? "") ?? 0.5
    public func distance2(_ o: Lab) -> Double {
        let dl = l - o.l, da = a - o.a, db = b - o.b
        return dl * dl + da * da + db * db
    }
}
