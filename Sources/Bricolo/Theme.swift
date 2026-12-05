import SwiftUI
import BricoloCore

enum Theme {
    static let accent = Color(red: 0.93, green: 0.36, blue: 0.13)
    static let yellow = Color(red: 0.98, green: 0.78, blue: 0.10)
}

func swatch(_ c: RGB8) -> Color { Color(red: Double(c.r) / 255, green: Double(c.g) / 255, blue: Double(c.b) / 255) }
