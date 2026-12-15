import SwiftUI
import AppKit
import UniformTypeIdentifiers
import BricoloCore

/// Onglet « Modèle 3D » : un fichier OBJ / STL / PLY devient un plan de briques, avec ses couleurs.
struct MeshView: View {
    @EnvironmentObject var m: AppModel
    @State private var dropping = false

    var body: some View {
        HStack(spacing: 0) {
            MeshSidebar().frame(width: 350)
            Divider()
            Group {
                if m.meshShowsResult, m.result != nil { Detail() }
                else if let sc = m.meshScene { preview(sc) }
                else { drop }
            }.frame(minWidth: 560, maxWidth: .infinity)
        }
        .onDrop(of: [.fileURL], isTargeted: $dropping) { providers in
            guard let p = providers.first else { return false }
            _ = p.loadObject(ofClass: URL.self) { url, _ in if let url { Task { @MainActor in m.loadMesh(url) } } }
            return true
        }
    }

    func preview(_ sc: ModelScene) -> some View {
        ZStack(alignment: .topLeading) {
            ViewerView(model: sc)
            VStack(alignment: .leading, spacing: 2) {
                Text(m.meshName ?? "").font(.headline)
                Text(L.t("Fais tourner le modèle pour vérifier qu'il est bien droit et de face, puis génère le plan.", "Turn the model to check it stands upright and faces front, then generate the plan.")).font(.caption).foregroundStyle(.secondary)
            }.padding(12).background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(.regularMaterial)).padding(28)
        }
    }

    var drop: some View {
        VStack(spacing: 16) {
            ZStack { Circle().fill(Theme.blue.opacity(0.13)).frame(width: 150, height: 150); IconBadge(symbol: "cube.transparent", tint: Theme.blue, size: 84) }.scaleEffect(dropping ? 1.08 : 1).animation(.spring(response: 0.35, dampingFraction: 0.6), value: dropping)
            Text(L.t("Dépose un modèle 3D ici", "Drop a 3D model here")).font(.system(size: 30, weight: .heavy, design: .rounded))
            Text(L.t("OBJ, STL ou PLY. Les couleurs (matériaux, textures, couleurs de sommets) sont reprises quand le fichier en contient.", "OBJ, STL or PLY. Colours (materials, textures, vertex colours) are kept when the file has them.")).font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: 420)
            Button { if let u = MeshView.pickFile() { m.loadMesh(u) } } label: { Label(L.t("Choisir un fichier…", "Choose a file…"), systemImage: "folder") }
                .buttonStyle(PrimaryButtonStyle(tint: Theme.blue))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(ZStack { RoundedRectangle(cornerRadius: 28, style: .continuous).fill(Color(nsColor: .controlBackgroundColor).opacity(0.8)); StudPattern(tint: Theme.blue, spacing: 30).clipShape(RoundedRectangle(cornerRadius: 28, style: .continuous)) }.padding(40))
        .overlay(RoundedRectangle(cornerRadius: 28, style: .continuous).strokeBorder(dropping ? AnyShapeStyle(Theme.gradient(Theme.blue)) : AnyShapeStyle(Theme.blue.opacity(0.3)), style: StrokeStyle(lineWidth: dropping ? 3 : 2, dash: [10, 8])).padding(40))
    }

    static func pickFile() -> URL? {
        let p = NSOpenPanel()
        p.allowedContentTypes = ["obj", "stl", "ply"].compactMap { UTType(filenameExtension: $0) }
        p.allowsMultipleSelection = false
        return p.runModal() == .OK ? p.url : nil
    }
}

struct MeshSidebar: View {
    @EnvironmentObject var m: AppModel

    var working: Bool { if case .working = m.phase { return true }; return false }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                IconBadge(symbol: "cube.transparent", tint: Theme.blue, size: 46)
                VStack(alignment: .leading, spacing: 2) {
                    Text(L.t("Modèle 3D", "3D model")).font(.system(size: 22, weight: .heavy, design: .rounded)).foregroundStyle(Theme.gradient(Theme.blue))
                    Text(L.t("D'un fichier 3D au plan de briques", "From a 3D file to a brick plan")).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
            }.padding(16)
            ScrollView {
                VStack(spacing: 12) {
                    fileCard
                    if m.meshData != nil { orientationCard; sizeCard }
                }.padding(.horizontal, 16).padding(.bottom, 12)
            }
            Divider()
            bottom.padding(16)
        }
        .background(Rectangle().fill(.thinMaterial))
    }

    func card<Content: View>(_ n: Int, _ title: String, @ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                IconBadge(symbol: n == 1 ? "doc.fill" : n == 2 ? "rotate.3d" : "ruler", tint: n == 1 ? Theme.blue : n == 2 ? Theme.purple : Theme.teal)
                Text(title).font(.system(size: 16, weight: .semibold, design: .rounded))
            }
            content()
        }.padding(14).frame(maxWidth: .infinity, alignment: .leading).cardBackground()
    }

    var fileCard: some View {
        card(1, L.t("Fichier", "File")) {
            if let mesh = m.meshData {
                Text(m.meshName ?? "").font(.callout.weight(.semibold))
                Text(L.t("\(mesh.triangleCount.formatted()) triangles", "\(mesh.triangleCount.formatted()) triangles")).font(.caption).foregroundStyle(.secondary)
                if mesh.hasColor {
                    Label(mesh.textures.isEmpty && mesh.vcol.isEmpty ? L.t("Couleurs des matériaux reprises", "Material colours kept") : L.t("Couleurs et textures reprises", "Colours and textures kept"), systemImage: "paintpalette").font(.caption).foregroundStyle(Theme.good)
                } else {
                    Label(L.t("Aucune couleur dans ce fichier", "No colour in this file"), systemImage: "paintpalette").font(.caption).foregroundStyle(.secondary)
                    ColorPicker(L.t("Couleur du modèle", "Model colour"), selection: Binding(get: { Color(nsColor: m.meshColor) }, set: { m.meshColor = NSColor($0); m.rebuildMeshPreview() }))
                }
                if m.meshNeedsTexture {
                    Label(L.t("Le fichier attend une texture introuvable.", "The file expects a texture that was not found."), systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(Theme.warn)
                    Button(L.t("Ajouter la texture…", "Add the texture…")) {
                        let p = NSOpenPanel(); p.allowedContentTypes = [.image]
                        if p.runModal() == .OK, let t = p.url, let u = m.meshURL { m.loadMesh(u, texture: t) }
                    }
                }
            } else {
                Text(L.t("Aucun fichier choisi.", "No file chosen.")).font(.callout).foregroundStyle(.secondary)
            }
            Button { if let u = MeshView.pickFile() { m.loadMesh(u) } } label: { Label(m.meshData == nil ? L.t("Choisir…", "Choose…") : L.t("Changer…", "Change…"), systemImage: "folder") }
        }
    }

    var orientationCard: some View {
        card(2, L.t("Orientation", "Orientation")) {
            Picker("", selection: Binding(get: { m.meshOptions.up }, set: { m.meshOptions.up = $0; m.rebuildMeshPreview() })) {
                Text(L.t("Y vers le haut", "Y is up")).tag(MeshUp.y)
                Text(L.t("Z vers le haut", "Z is up")).tag(MeshUp.z)
                Text(L.t("Y vers le bas", "Y is down")).tag(MeshUp.negY)
                Text(L.t("Z vers le bas", "Z is down")).tag(MeshUp.negZ)
            }.labelsHidden()
            HStack {
                Button { m.meshOptions.yawQuarter -= 1; m.rebuildMeshPreview() } label: { Label(L.t("Tourner", "Turn"), systemImage: "arrow.counterclockwise") }
                Button { m.meshOptions.yawQuarter += 1; m.rebuildMeshPreview() } label: { Label(L.t("Tourner", "Turn"), systemImage: "arrow.clockwise") }
            }
            Text(L.t("Si le modèle est couché ou à l'envers, change l'axe. Tourne-le pour qu'il regarde la caméra.", "If the model lies down or is upside down, change the axis. Turn it to face the camera.")).font(.caption).foregroundStyle(.secondary)
        }
    }

    var sizeCard: some View {
        card(3, L.t("Taille", "Size")) {
            HStack(alignment: .firstTextBaseline) {
                Text("\(m.meshOptions.studs)").font(.system(size: 30, weight: .bold, design: .rounded))
                Text(L.t("tenons pour la plus grande dimension", "studs for the longest side")).font(.caption).foregroundStyle(.secondary)
            }
            Slider(value: Binding(get: { Double(m.meshOptions.studs) }, set: { m.meshOptions.studs = Int($0.rounded()); m.rebuildMeshPreview() }), in: 16...80, step: 1)
            Text(L.t("≈ \(String(format: "%.0f", Double(m.meshOptions.studs) * 0.8)) cm. Plus c'est grand, plus il y a de détails (et de pièces).", "≈ \(String(format: "%.0f", Double(m.meshOptions.studs) * 0.8)) cm. Bigger means more detail (and more pieces).")).font(.caption).foregroundStyle(.secondary)
            Stepper(L.t("Couleurs de briques : \(m.lego.paletteSize)", "Brick colours: \(m.lego.paletteSize)"), value: $m.lego.paletteSize, in: 2...16)
        }
    }

    @ViewBuilder var bottom: some View {
        VStack(spacing: 8) {
            if case .working(let p, let msg) = m.phase {
                ProgressView(value: p) { Text(msg).font(.caption).foregroundStyle(.secondary) }
            } else if case .failed(let msg) = m.phase {
                Label(msg, systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(Theme.bad)
            }
            if m.meshShowsResult {
                Button { m.meshShowsResult = false } label: { Text(L.t("Revoir le modèle 3D", "Back to the 3D model")).frame(maxWidth: .infinity) }.controlSize(.large)
            }
            Button { m.generateFromMesh() } label: {
                Label(L.t("Générer le plan", "Generate the plan"), systemImage: "wand.and.stars").frame(maxWidth: .infinity)
            }.buttonStyle(PrimaryButtonStyle(tint: Theme.blue)).disabled(m.meshData == nil || working)
            Text(m.meshData == nil ? L.t("Choisis d'abord un fichier 3D.", "Choose a 3D file first.") : L.t("Le plan est aussi enregistré dans la Bibliothèque.", "The plan is also saved to the Library.")).font(.caption2).foregroundStyle(.secondary)
        }
    }
}
