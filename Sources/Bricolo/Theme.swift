import SwiftUI
import BricoloCore

// MARK: - Palette : une couleur par grande section, inspirée des briques

enum Theme {
    static let accent = Color(red: 0.96, green: 0.34, blue: 0.16)
    static let yellow = Color(red: 0.99, green: 0.78, blue: 0.10)
    static let blue = Color(red: 0.16, green: 0.46, blue: 0.96)
    static let purple = Color(red: 0.56, green: 0.34, blue: 0.94)
    static let teal = Color(red: 0.08, green: 0.70, blue: 0.72)
    static let pink = Color(red: 0.95, green: 0.30, blue: 0.56)
    static let good = Color(red: 0.16, green: 0.68, blue: 0.38)
    static let warn = Color(red: 0.96, green: 0.62, blue: 0.10)
    static let bad = Color(red: 0.88, green: 0.24, blue: 0.24)
    static let radius: CGFloat = 16
    static let surface = Color(nsColor: .controlBackgroundColor)
    static let stroke = Color.primary.opacity(0.07)

    /// Dégradé « brique » : de la couleur vers une teinte voisine plus chaude, pour les boutons, pastilles et bandeaux.
    static func gradient(_ c: Color) -> LinearGradient {
        LinearGradient(colors: [c.opacity(0.95), c.mix(with: .pink, by: 0.28)], startPoint: .topLeading, endPoint: .bottomTrailing)
    }
    static let accentGradient = LinearGradient(colors: [Color(red: 1.0, green: 0.55, blue: 0.14), Color(red: 0.94, green: 0.22, blue: 0.30)], startPoint: .topLeading, endPoint: .bottomTrailing)
}

extension Color {
    func mix(with other: Color, by t: Double) -> Color {
        let a = NSColor(self).usingColorSpace(.sRGB) ?? .gray, b = NSColor(other).usingColorSpace(.sRGB) ?? .gray
        return Color(red: a.redComponent * (1 - t) + b.redComponent * t, green: a.greenComponent * (1 - t) + b.greenComponent * t, blue: a.blueComponent * (1 - t) + b.blueComponent * t)
    }
}

func swatch(_ c: RGB8) -> Color { Color(red: Double(c.r) / 255, green: Double(c.g) / 255, blue: Double(c.b) / 255) }

enum AppSection: CaseIterable {
    case photos, model, library, notices
    var color: Color {
        switch self { case .photos: return Theme.accent; case .model: return Theme.blue; case .library: return Theme.purple; case .notices: return Color(red: 0.95, green: 0.66, blue: 0.05) }
    }
    var icon: String {
        switch self { case .photos: return "camera.viewfinder"; case .model: return "cube.transparent"; case .library: return "square.stack.3d.up.fill"; case .notices: return "books.vertical.fill" }
    }
    var title: String {
        switch self { case .photos: return L.t("Photos", "Photos"); case .model: return L.t("Modèle 3D", "3D model"); case .library: return L.t("Bibliothèque", "Library"); case .notices: return L.t("Notices LEGO", "LEGO manuals") }
    }
}

extension AppModel {
    var section: AppSection { showNotices ? .notices : showMesh ? .model : showLibrary ? .library : .photos }
}

// MARK: - Fond : dégradés doux et motif de tenons

/// Rangées de tenons (les picots des briques), très discrètes, comme texture de fond.
struct StudPattern: View {
    var tint: Color = .primary
    var spacing: CGFloat = 34
    var body: some View {
        Canvas { ctx, size in
            let r = spacing * 0.26
            var y: CGFloat = spacing / 2
            var row = 0
            while y < size.height + spacing {
                var x: CGFloat = spacing / 2 + (row % 2 == 0 ? 0 : spacing / 2)
                while x < size.width + spacing {
                    let rect = CGRect(x: x - r, y: y - r, width: r * 2, height: r * 2)
                    ctx.fill(Path(ellipseIn: rect), with: .color(tint.opacity(0.04)))
                    ctx.stroke(Path(ellipseIn: rect), with: .color(tint.opacity(0.05)), lineWidth: 1)
                    x += spacing
                }
                y += spacing; row += 1
            }
        }.allowsHitTesting(false)
    }
}

struct AppBackground: View {
    var tint: Color
    var body: some View {
        ZStack {
            Color(nsColor: .windowBackgroundColor)
            RadialGradient(colors: [tint.opacity(0.20), .clear], center: .topLeading, startRadius: 0, endRadius: 620)
            RadialGradient(colors: [tint.mix(with: .blue, by: 0.5).opacity(0.13), .clear], center: .bottomTrailing, startRadius: 0, endRadius: 560)
            StudPattern(tint: tint)
        }.ignoresSafeArea()
    }
}

// MARK: - Cartes, pastilles, boutons

/// Carte : verre dépoli sur le fond coloré, bord clair, ombre douce.
struct CardBackground: ViewModifier {
    var highlighted = false
    var tint: Color = Theme.accent
    func body(content: Content) -> some View {
        content
            .background(RoundedRectangle(cornerRadius: Theme.radius, style: .continuous).fill(Color(nsColor: .controlBackgroundColor).opacity(0.86)))
            .overlay(RoundedRectangle(cornerRadius: Theme.radius, style: .continuous).strokeBorder(highlighted ? tint.opacity(0.75) : Color.primary.opacity(0.07), lineWidth: highlighted ? 2 : 1))
            .shadow(color: highlighted ? tint.opacity(0.28) : .black.opacity(0.07), radius: highlighted ? 14 : 8, y: highlighted ? 6 : 3)
    }
}
extension View { func cardBackground(highlighted: Bool = false, tint: Color = Theme.accent) -> some View { modifier(CardBackground(highlighted: highlighted, tint: tint)) } }

/// Pastille d'icône : carré arrondi en dégradé, symbole blanc.
struct IconBadge: View {
    var symbol: String
    var tint: Color = Theme.accent
    var size: CGFloat = 28
    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: size * 0.46, weight: .bold)).foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(RoundedRectangle(cornerRadius: size * 0.3, style: .continuous).fill(Theme.gradient(tint)))
            .shadow(color: tint.opacity(0.35), radius: 4, y: 2)
    }
}

/// En-tête d'écran : grande pastille colorée, titre arrondi, sous-titre.
struct SectionHeader<Trailing: View>: View {
    var section: AppSection
    var title: String
    var subtitle: String
    @ViewBuilder var trailing: () -> Trailing
    var body: some View {
        HStack(spacing: 14) {
            IconBadge(symbol: section.icon, tint: section.color, size: 46)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 24, weight: .bold, design: .rounded))
                Text(subtitle).font(.callout).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 12)
            trailing()
        }
        .padding(.horizontal, 22).padding(.top, 18).padding(.bottom, 14)
    }
}

/// Bouton principal : dégradé, lueur colorée, léger enfoncement.
struct PrimaryButtonStyle: ButtonStyle {
    var tint: Color? = nil
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        let fill: AnyShapeStyle = tint.map { AnyShapeStyle(Theme.gradient($0)) } ?? AnyShapeStyle(Theme.accentGradient)
        configuration.label
            .font(.system(size: 14, weight: .semibold, design: .rounded))
            .foregroundStyle(.white)
            .lineLimit(1)
            .padding(.horizontal, 16).padding(.vertical, 9)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(fill))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(.white.opacity(0.28), lineWidth: 1).blendMode(.plusLighter))
            .shadow(color: (tint ?? Theme.accent).opacity(enabled ? 0.38 : 0), radius: 10, y: 4)
            .saturation(enabled ? 1 : 0.1).opacity(enabled ? 1 : 0.45)
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

/// Bouton secondaire : fond translucide, bord fin.
struct SoftButtonStyle: ButtonStyle {
    var tint: Color = .primary
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13, weight: .medium, design: .rounded))
            .foregroundStyle(tint == .primary ? Color.primary : tint)
            .padding(.horizontal, 12).padding(.vertical, 6)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(tint.opacity(tint == .primary ? 0.07 : 0.13)))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(tint.opacity(0.14), lineWidth: 1))
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
    }
}

/// Pastille d'information (valeur + libellé), teintée.
struct Chip: View {
    var value: String
    var label: String
    var tint: Color? = nil
    var icon: String? = nil
    var body: some View {
        let c = tint ?? Color.secondary
        HStack(alignment: .firstTextBaseline, spacing: 5) {
            if let icon { Image(systemName: icon).font(.system(size: 11, weight: .bold)).foregroundStyle(c) }
            Text(value).font(.system(size: 14, weight: .bold, design: .rounded)).monospacedDigit()
            Text(label).font(.caption).foregroundStyle(.secondary)
        }
        .fixedSize()
        .padding(.horizontal, 11).padding(.vertical, 6)
        .background(Capsule().fill(c.opacity(tint == nil ? 0.08 : 0.14)))
        .overlay(Capsule().strokeBorder(c.opacity(0.18), lineWidth: 1))
    }
}

// MARK: - Sélecteur de section (barre de fenêtre)

struct ModeSwitcher: View {
    @EnvironmentObject var m: AppModel
    var body: some View {
        HStack(spacing: 3) {
            seg(.photos) { m.showLibrary = false; m.showNotices = false; m.showMesh = false }
            seg(.model) { m.showMesh = true; m.showNotices = false; m.showLibrary = false }
            seg(.library, badge: m.library.entries.isEmpty ? nil : "\(m.library.entries.count)") { m.showLibrary = true; m.showNotices = false; m.showMesh = false }
            seg(.notices) { m.showNotices = true }
        }
        .padding(3)
        .background(Capsule().fill(.regularMaterial))
        .overlay(Capsule().strokeBorder(Color.primary.opacity(0.08), lineWidth: 1))
    }
    func seg(_ s: AppSection, badge: String? = nil, _ action: @escaping () -> Void) -> some View {
        let on = m.section == s
        return Button { withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) { action() } } label: {
            HStack(spacing: 7) {
                Image(systemName: s.icon).font(.system(size: 13, weight: .semibold)).foregroundStyle(on ? Color.white : s.color)
                Text(s.title).font(.system(size: 13, weight: on ? .semibold : .medium, design: .rounded)).fixedSize()
                if let badge { Text(badge).font(.system(size: 10, weight: .bold)).padding(.horizontal, 6).padding(.vertical, 1)
                    .background(Capsule().fill(on ? Color.white.opacity(0.28) : s.color.opacity(0.16))) }
            }
            .padding(.horizontal, 14).padding(.vertical, 6)
            .foregroundStyle(on ? Color.white : Color.primary)
            .background(Capsule().fill(on ? AnyShapeStyle(Theme.gradient(s.color)) : AnyShapeStyle(Color.clear)))
            .shadow(color: on ? s.color.opacity(0.35) : .clear, radius: 6, y: 2)
            .contentShape(Capsule())
        }.buttonStyle(.plain)
    }
}
