import SwiftUI
import UniformTypeIdentifiers
import BricoloCore

struct ContentView: View {
    @EnvironmentObject var m: AppModel

    var body: some View {
        Group {
            if m.showNotices {
                NoticesView()
            } else if m.showMesh {
                MeshView()
            } else {
                HStack(spacing: 0) {
                    if !m.showLibrary { Sidebar().frame(width: 350); Divider() }
                    Group { if m.showLibrary { LibraryView() } else { Detail() } }.frame(minWidth: 560, maxWidth: .infinity)
                }
            }
        }
        .background(AppBackground(tint: m.section.color).animation(.easeInOut(duration: 0.35), value: m.section))
        .frame(minWidth: 980, minHeight: 680)
        .toolbar { ToolbarItem(placement: .principal) { ModeSwitcher() } }
        .alert(m.statusMessage ?? "", isPresented: Binding(get: { m.statusMessage != nil }, set: { if !$0 { m.statusMessage = nil } })) {
            Button("OK", role: .cancel) {}
        }
    }
}

/// Sélecteur de fichiers image (plusieurs choix possibles).
func pickImages(multiple: Bool = true) -> [URL] {
    let p = NSOpenPanel(); p.allowedContentTypes = [.image]; p.allowsMultipleSelection = multiple
    return p.runModal() == .OK ? p.urls : []
}

// MARK: - Colonne de gauche : trois étapes, le bouton d'action toujours visible en bas

struct Sidebar: View {
    @EnvironmentObject var m: AppModel
    @State private var showOptions = false

    var body: some View {
        VStack(spacing: 0) {
            header
            ScrollView {
                VStack(spacing: 12) {
                    photosCard
                    sizeCard
                    optionsCard
                }.padding(.horizontal, 16).padding(.bottom, 12)
            }
            Divider()
            actionBar
        }
        .background(Rectangle().fill(.thinMaterial))
    }

    var header: some View {
        HStack(spacing: 12) {
            Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 50, height: 50).shadow(color: Theme.accent.opacity(0.4), radius: 8, y: 3)
            VStack(alignment: .leading, spacing: 1) {
                Text("Bricolo").font(.system(size: 27, weight: .heavy, design: .rounded)).foregroundStyle(Theme.accentGradient)
                Text(L.t("De la photo au plan de construction", "From photo to building plan")).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
        }.padding(.horizontal, 16).padding(.top, 14).padding(.bottom, 12)
    }

    func card<C: View>(_ n: Int, _ title: String, trailing: AnyView = AnyView(EmptyView()), @ViewBuilder _ content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 9) {
                IconBadge(symbol: n == 1 ? "photo.on.rectangle.angled" : "ruler", tint: n == 1 ? Theme.accent : Theme.blue)
                Text(title).font(.system(size: 16, weight: .semibold, design: .rounded))
                Spacer()
                trailing
            }
            content()
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .cardBackground()
    }

    // 1 · Photos
    var photosCard: some View {
        card(1, L.t("Photos", "Photos")) {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 4), spacing: 8) {
                ForEach(m.slots) { PhotoSlotView(slot: $0) }
            }
            Text(L.t("Une photo suffit. Avec plusieurs vues (face, côté, dos), le résultat est plus fidèle. Fond uni de préférence.",
                     "One photo is enough. More views (front, side, back) give a more faithful result. Plain background preferred."))
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                Button { m.addImages(pickImages()) } label: { Label(L.t("Choisir…", "Choose…"), systemImage: "photo.on.rectangle") }
                SheetDropZone()
            }.controlSize(.regular)
            HStack(spacing: 14) {
                Button(L.t("Exemple", "Example")) { m.loadDemo() }
                Button(L.t("Exemple de planche", "Sheet example")) { m.loadSheetDemo() }
                Spacer()
                if m.slots.contains(where: { $0.image != nil || $0.cutout != nil }) || m.result != nil {
                    Button { m.clearAll() } label: { Label(L.t("Tout effacer", "Clear all"), systemImage: "trash") }
                }
            }.buttonStyle(.link).font(.caption)
        }
    }

    // 2 · Taille
    var sizeCard: some View {
        let studs = m.scaleMode == .studs
        let big: String = {
            switch m.scaleMode {
            case .studs: return "\(Int(m.scaleValue))"
            default: return String(format: "%.1f", m.scaleValue)
            }
        }()
        let unit: String = {
            switch m.scaleMode {
            case .studs: return L.t("tenons de large", "studs wide")
            case .heightCM: return L.t("cm de haut", "cm tall")
            case .widthCM: return L.t("cm de large", "cm wide")
            }
        }()
        return card(2, L.t("Taille", "Size"), trailing: AnyView(
            Picker("", selection: $m.scaleMode) { ForEach(ScaleMode.allCases) { Text($0.label).tag($0) } }.labelsHidden().controlSize(.small).fixedSize()
        )) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(big).font(.system(size: 30, weight: .bold, design: .rounded)).monospacedDigit()
                Text(unit).foregroundStyle(.secondary)
                Spacer()
                if studs { Text(String(format: "≈ %.0f cm", m.scaleValue * 0.8)).font(.callout).foregroundStyle(.secondary) }
            }
            Slider(value: Binding(get: { m.scaleValue }, set: { m.scaleValue = $0; m.sizeIsAuto = false }), in: studs ? 8...96 : 5...150, step: studs ? 1 : 0.5)
            Text(L.t("Plus c'est grand, plus il y a de détails (et de pièces).", "The bigger, the more detail (and pieces)."))
                .font(.caption).foregroundStyle(.secondary)
            if let f = m.fidelity, !(f.shape >= 0.88 && f.wrong < 25) {
                let good = false, bad = f.shape < 0.75 || f.wrong > 40
                HStack(alignment: .top, spacing: 6) {
                    Image(systemName: bad ? "xmark.octagon.fill" : good ? "checkmark.seal.fill" : "exclamationmark.triangle.fill").foregroundStyle(bad ? .red : good ? .green : .orange)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(L.t("Fidélité aux photos : forme \(Int(f.shape * 100)) %, couleurs fausses \(Int(f.wrong)) %", "Fidelity to the photos: shape \(Int(f.shape * 100)) %, wrong colours \(Int(f.wrong)) %")).font(.caption.bold())
                        if !good {
                            Text(bad ? L.t("Le plan s'écarte nettement des photos. Causes probables : vues de la planche pas à la même échelle ou pas du même objet, objet trop fin ou transparent, taille trop petite. Essayez d'autres images ou plus de tenons.",
                                           "The plan clearly departs from the photos. Likely causes: sheet views at different scales or of different objects, very thin or transparent object, size too small. Try other images or more studs.")
                                     : L.t("Écart modéré avec les photos : les détails fins seront approximatifs.", "Moderate departure from the photos: fine details will be approximate.")).font(.caption2).foregroundStyle(.secondary)
                        }
                    }
                }
            }
            if studs, let a = m.advice {
                let low = m.scaleValue < Double(a.recommendedStuds) * 0.75
                HStack(alignment: .top, spacing: 6) {
                    Image(systemName: low ? "exclamationmark.triangle.fill" : "checkmark.circle").foregroundStyle(low ? .orange : .green)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(low
                             ? L.t("Trop petit pour cette image : ses plus petits détails (yeux, motifs…) seront écrasés en carrés, comme un rond sur une image pixelisée. Conseil : environ \(a.recommendedStuds) tenons.",
                                   "Too small for this image: its smallest details (eyes, patterns…) will be squashed into squares, like a circle on a pixelated picture. Advice: about \(a.recommendedStuds) studs.")
                             : L.t("Taille suffisante pour les détails de cette image (conseil : environ \(a.recommendedStuds) tenons).",
                                   "Big enough for this image's details (advice: about \(a.recommendedStuds) studs)."))
                            .font(.caption).foregroundStyle(low ? .primary : .secondary)
                        if m.sizeIsAuto { Text(L.t("Taille réglée automatiquement d'après l'image (limitée à 64 tenons) ; déplacez le curseur pour choisir.", "Size set automatically from the image (capped at 64 studs); move the slider to choose.")).font(.caption2).foregroundStyle(.secondary) }
                        if low { Button(L.t("Utiliser \(a.recommendedStuds) tenons", "Use \(a.recommendedStuds) studs")) { m.scaleValue = Double(a.recommendedStuds); m.sizeIsAuto = false }.controlSize(.small) }
                    }
                }
            }
            if m.slots.contains(where: { $0.silhouette != nil }), !m.useNeural || !m.pixalReady, m.slots.filter({ $0.silhouette != nil }).allSatisfy({ $0.angle % 180 == 0 }) || m.slots.filter({ $0.silhouette != nil }).allSatisfy({ $0.angle % 180 == 90 }) {
                HStack { Text(L.t("Profondeur", "Depth")).font(.caption)
                    Slider(value: $m.depthPct, in: 20...120); Text("\(Int(m.depthPct)) %").font(.caption).monospacedDigit() }
            }
        }
    }

    // 3 · Options (repliées : tout est déjà réglé par défaut)
    var optionsCard: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button { withAnimation(.easeInOut(duration: 0.2)) { showOptions.toggle() } } label: {
                HStack(spacing: 8) {
                    IconBadge(symbol: "slider.horizontal.3", tint: Theme.purple)
                    Text(L.t("Options avancées", "Advanced options")).font(.system(size: 16, weight: .semibold, design: .rounded))
                    Spacer()
                    Image(systemName: "chevron.right").rotationEffect(.degrees(showOptions ? 90 : 0)).foregroundStyle(.secondary).font(.caption.bold())
                }.contentShape(Rectangle())
            }.buttonStyle(.plain)
            if showOptions { options.padding(.top, 12) }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .cardBackground()
    }

    var options: some View {
        VStack(alignment: .leading, spacing: 12) {
            Picker(L.t("Détourage", "Cut-out"), selection: $m.segmentation) {
                Text(L.t("Automatique", "Automatic")).tag(SegmentationMethod.auto)
                Text(L.t("Fond uni", "Plain background")).tag(SegmentationMethod.plainBackground)
            }
            if m.segmentation == .plainBackground {
                HStack { Text(L.t("Tolérance", "Tolerance")).font(.caption)
                    Slider(value: $m.tolerance, in: 10...120) { editing in if !editing { m.reprocessAll() } } }
            }
            Picker(L.t("Couleurs", "Colours"), selection: $m.lego.palette) {
                Text(L.t("Palette adaptée", "Adapted palette")).tag(PaletteMode.reduced)
                Text(L.t("Palette complète", "Full palette")).tag(PaletteMode.complete)
                Text(L.t("Une seule couleur", "Single colour")).tag(PaletteMode.mono)
            }
            if m.lego.palette == .reduced {
                HStack { Text(L.t("Nombre de couleurs", "Number of colours")).font(.caption)
                    Slider(value: Binding(get: { Double(m.lego.paletteSize) }, set: { m.lego.paletteSize = Int($0) }), in: 4...32, step: 1)
                    Text("\(m.lego.paletteSize)").font(.caption).monospacedDigit().frame(width: 24) }
            }
            HStack { Text(L.t("Lissage des couleurs", "Colour smoothing")).font(.caption)
                Slider(value: Binding(get: { Double(m.lego.colorSmoothing) }, set: { m.lego.colorSmoothing = Int($0) }), in: 0...3, step: 1) }
            Divider()
            networkSection
            Toggle(isOn: $m.lego.grounded) {
                Text(L.t("Poser sur une plaque de base", "Stand on a base plate"))
            }
            Text(m.lego.grounded
                 ? L.t("Tout touche la plaque : des piliers relient les parties en vol (ailes, bras levés).", "Everything touches the plate: pillars connect floating parts (wings, raised arms).")
                 : L.t("Modèle libre, à tenir en main : aucun pilier ni plaque, seules les pièces doivent tenir entre elles.", "Free model to hold in your hands: no pillars or plate, pieces only need to hold together."))
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Toggle(L.t("Pièces de forme (pentes, courbes…)", "Shaped pieces (slopes, curves…)"), isOn: $m.lego.shapes)
            Text(L.t("Utilise tout le catalogue : pentes, courbes, cônes, cales… partout où elles collent mieux à la surface que des briques droites.", "Uses the whole catalogue: slopes, curves, cones, wedges… wherever they fit the surface better than straight bricks."))
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Toggle(L.t("Arrondir les volumes", "Round the volumes"), isOn: $m.roundVolumes)
                .disabled(m.pixalReady && m.useNeural)
            Picker(L.t("Intérieur", "Inside"), selection: $m.lego.hollow) {
                Text(L.t("Plein", "Solid")).tag(0); Text(L.t("Creux (coque 1)", "Hollow (shell 1)")).tag(1); Text(L.t("Creux (coque 2)", "Hollow (shell 2)")).tag(2)
            }
            Picker(L.t("Taille des pièces", "Piece size"), selection: $m.lego.pieceCap) {
                Text(L.t("Petites", "Small")).tag(PieceCap.small); Text(L.t("Moyennes", "Medium")).tag(PieceCap.normal); Text(L.t("Grandes", "Large")).tag(PieceCap.large)
            }
        }
    }

    @ViewBuilder var networkSection: some View {
        if m.pixalReady {
            Toggle(L.t("Forme devinée par le réseau (Pixal3D)", "Shape inferred by the network (Pixal3D)"), isOn: $m.useNeural)
            Text(m.useNeural
                 ? L.t("Idéal pour un personnage ou un objet à une seule photo. Pour une forme simple à ailes ou ailerons plats (fusée, avion), décochez : les silhouettes de vos photos les rendent plus fidèlement.",
                       "Best for a character or an object from a single photo. For a simple shape with flat wings or fins (rocket, plane), untick it: the silhouettes of your photos render them more faithfully.")
                 : L.t("Mode silhouettes : fidèle pour les formes simples vues de face et de côté. Les parties fines ou creuses (éventail, tête ronde) deviennent des dalles : cochez le réseau pour ces cas.",
                       "Silhouette mode: faithful for simple shapes seen from front and side. Thin or hollow parts (fan, round head) become slabs: tick the network for those."))
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        } else if let inst = m.installing {
            VStack(alignment: .leading, spacing: 3) {
                ProgressView(value: inst.0)
                Text(L.t("Téléchargement du modèle… ", "Downloading the model… ") + "\(Int(inst.0 * 100)) %").font(.caption).foregroundStyle(.secondary)
            }
        } else {
            VStack(alignment: .leading, spacing: 4) {
                Text(m.pixalPitch).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if m.pixalHelperPresent {
                    Button(L.t("Télécharger le modèle", "Download the model")) { m.installPixal() }.controlSize(.small)
                }
                if let e = m.installError { Text(e).font(.caption).foregroundStyle(.red) }
            }
        }
    }

    // Barre d'action toujours visible
    var actionBar: some View {
        VStack(spacing: 8) {
            Button { m.generate() } label: {
                Label(L.t("Générer le plan", "Generate the plan"), systemImage: "wand.and.stars")
                    .frame(maxWidth: .infinity).padding(.vertical, 5)
            }
            .buttonStyle(PrimaryButtonStyle())
            .disabled(!m.canGenerate).keyboardShortcut(.return, modifiers: .command)
            switch m.phase {
            case .working(let p, let msg):
                HStack(alignment: .center, spacing: 10) {
                    ProgressView(value: p) { Text(msg).font(.caption) }
                    Button(L.t("Annuler", "Cancel")) { m.cancelGeneration() }.controlSize(.small)
                }
            case .failed(let e): Text(e).font(.caption).foregroundStyle(.red)
            default:
                if m.usableViews.isEmpty { Text(L.t("Ajoutez une photo pour commencer.", "Add a photo to start.")).font(.caption).foregroundStyle(.secondary) }
            }
            if m.db == nil { Text(L.t("Base de pièces introuvable.", "Parts database not found.")).foregroundStyle(.red).font(.caption) }
        }.padding(16)
    }
}

struct SheetDropZone: View {
    @EnvironmentObject var m: AppModel
    @State private var targeted = false
    var body: some View {
        Button {
            if let u = pickImages(multiple: false).first { m.importSheet(url: u) }
        } label: { Label(L.t("Planche…", "Sheet…"), systemImage: "rectangle.split.3x1") }
        .help(m.sheetInfo ?? L.t("Une image qui contient plusieurs vues (face, côté, dos), ou une grille de sprites.", "One image holding several views (front, side, back), or a sprite grid."))
        .onDrop(of: [.fileURL], isTargeted: $targeted) { providers in
            guard let p = providers.first else { return false }
            _ = p.loadObject(ofClass: URL.self) { url, _ in if let url { Task { @MainActor in m.importSheet(url: url) } } }
            return true
        }
    }
}

struct PhotoSlotView: View {
    @EnvironmentObject var m: AppModel
    let slot: PhotoSlot
    @State private var targeted = false
    var short: String {
        switch slot.id { case 0: return L.t("Face", "Front"); case 90: return L.t("Droite", "Right"); case 180: return L.t("Dos", "Back"); default: return L.t("Gauche", "Left") }
    }
    var body: some View {
        VStack(spacing: 4) {
            ZStack {
                RoundedRectangle(cornerRadius: 10).fill(Color.secondary.opacity(0.10))
                if let cut = slot.cutout {
                    Image(nsImage: cut).resizable().scaledToFit().padding(4)
                } else if slot.busy {
                    ProgressView().controlSize(.small)
                } else {
                    Image(systemName: "plus").font(.title3).foregroundStyle(.tertiary)
                }
                if slot.image != nil || slot.cutout != nil {
                    VStack { HStack { Spacer()
                        Button { m.removeImage(slot: slot.id) } label: {
                            Image(systemName: "xmark").font(.system(size: 8, weight: .bold)).padding(4).background(.thinMaterial, in: Circle())
                        }.buttonStyle(.plain).help(L.t("Retirer cette photo", "Remove this photo"))
                    }; Spacer() }.padding(3)
                }
            }
            .aspectRatio(0.8, contentMode: .fit)
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(targeted ? Theme.accent : (slot.cutout == nil ? Color.secondary.opacity(0.35) : .clear),
                                                                    style: StrokeStyle(lineWidth: targeted ? 2 : 1, dash: slot.cutout == nil ? [4] : [])))
            Text(short).font(.caption2).foregroundStyle(slot.cutout == nil ? .secondary : .primary)
        }
        .contentShape(Rectangle())
        .onTapGesture { if let u = pickImages(multiple: false).first { m.loadURL(u, slot: slot.id) } }
        .help(slot.title)
        .contextMenu {
            if slot.silhouette != nil {
                ForEach(m.slots.filter { $0.id != slot.id }) { other in
                    Button(L.t("Échanger avec « \(other.title) »", "Swap with “\(other.title)”")) { m.swapSlots(slot.id, other.id) }
                }
            }
        }
        .onDrop(of: [.fileURL], isTargeted: $targeted) { providers in
            guard let p = providers.first else { return false }
            _ = p.loadObject(ofClass: URL.self) { url, _ in if let url { Task { @MainActor in m.loadURL(url, slot: slot.id) } } }
            return true
        }
    }
}

// MARK: - Colonne de droite

struct Detail: View {
    @EnvironmentObject var m: AppModel
    var body: some View {
        if let scene = m.scene, let r = m.result {
            VStack(spacing: 0) {
                PhaseStrip()
                HStack(spacing: 14) {
                    if m.tab.isBrickPhase {
                        Picker("", selection: $m.tab) {
                            Text(L.t("Aperçu 3D", "3D preview")).tag(ResultTab.preview)
                            Text(ResultTab.layers.label).tag(ResultTab.layers)
                            Text(ResultTab.parts.label).tag(ResultTab.parts)
                        }.pickerStyle(.segmented).labelsHidden().frame(width: 280)
                    } else {
                        Text(phaseTitle).font(.system(size: 16, weight: .semibold, design: .rounded))
                    }
                    Spacer()
                    Menu {
                        Button(L.t("Manuel PDF…", "PDF manual…")) { ExportActions.pdf(m) }
                        Button(L.t("Modèle LDraw (.ldr)…", "LDraw model (.ldr)…")) { ExportActions.ldraw(m) }
                        Button(L.t("Liste des pièces (.csv)…", "Parts list (.csv)…")) { ExportActions.csv(m) }
                    } label: { Label(L.t("Exporter", "Export"), systemImage: "square.and.arrow.up") }
                    .menuStyle(.borderedButton).fixedSize()
                }.padding(.horizontal, 14).padding(.vertical, 8)
                if m.tab.isBrickPhase { Stats(r: r).frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 16).padding(.bottom, 10) }
                Divider()
                switch m.tab {
                case .reference: ReferencePhase()
                case .volume: DetectedPhase()
                case .corrected: ShapePhase(scene: m.volumeFinalScene, caption: L.t("Le volume tel qu'il part vers les briques, après comblement des trous et symétrie, toujours en gris. Si c'est net ici mais faux en briques, le défaut vient de la conversion.", "The volume as it goes to bricks, after hole closing and symmetry, still grey. If it is clean here but wrong in bricks, the defect comes from conversion."))
                case .colors: ColorPhase()
                case .preview: ViewerView(model: scene).onAppear { scene.apply(step: 0, display: .all, highlight: false) }
                case .layers: LayersView(scene: scene)
                case .parts: PartsView()
                }
            }
        } else {
            Welcome()
        }
    }
    var phaseTitle: String {
        switch m.tab {
        case .reference: return L.t("Images de référence", "Reference images")
        case .volume: return L.t("Forme détectée", "Detected shape")
        case .corrected: return L.t("Forme corrigée", "Corrected shape")
        case .colors: return L.t("Couleurs", "Colours")
        default: return ""
        }
    }
}

/// Bandeau des phases du calcul : cliquer pour inspecter ce que chaque étape a produit.
struct PhaseStrip: View {
    @EnvironmentObject var m: AppModel
    func value(_ t: ResultTab) -> String {
        switch t {
        case .reference: return m.referenceImage != nil ? L.t("photos lues", "photos read") : "—"
        case .volume: return m.volumeScene != nil ? L.t("réseau 3D", "3D network") : "—"
        case .corrected: if let v = m.voxels { return "\(v.filled.filter { $0 }.count / 1000) k " + L.t("cases", "cells") } else { return "—" }
        case .colors: return "\(m.result?.palette.count ?? 0) " + L.t("couleurs", "colours")
        default: return "\(m.result?.pieces.count ?? 0) " + L.t("pièces", "pieces")
        }
    }
    func tint(_ t: ResultTab) -> Color {
        switch t { case .reference: return Theme.blue; case .volume: return Theme.purple; case .corrected: return Theme.teal; case .colors: return Theme.pink; default: return Theme.accent }
    }
    var body: some View {
        HStack(spacing: 8) {
            ForEach(Array(ResultTab.phases.enumerated()), id: \.element) { i, t in
                let on = (t == .preview) ? m.tab.isBrickPhase : m.tab == t
                let c = tint(t)
                Button { withAnimation(.easeInOut(duration: 0.15)) { m.tab = t } } label: {
                    HStack(spacing: 7) {
                        Image(systemName: t.symbol).font(.system(size: 13, weight: .bold))
                            .foregroundStyle(on ? c : .white)
                            .frame(width: 26, height: 26)
                            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(on ? Color.white : c))
                        VStack(alignment: .leading, spacing: 1) {
                            Text(t.label).font(.system(size: 12, weight: .semibold, design: .rounded)).lineLimit(1).minimumScaleFactor(0.6)
                            Text(value(t)).font(.system(size: 10.5)).opacity(0.8).lineLimit(1).minimumScaleFactor(0.7)
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 8).padding(.vertical, 8)
                    .frame(maxWidth: .infinity)
                    .foregroundStyle(on ? Color.white : Color.primary)
                    .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(on ? AnyShapeStyle(Theme.gradient(c)) : AnyShapeStyle(Color(nsColor: .controlBackgroundColor).opacity(0.8))))
                    .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(on ? Color.white.opacity(0.3) : c.opacity(0.22), lineWidth: 1))
                    .shadow(color: on ? c.opacity(0.35) : .black.opacity(0.04), radius: on ? 9 : 3, y: on ? 4 : 1)
                }.buttonStyle(.plain)
            }
        }.padding(.horizontal, 12).padding(.top, 12).padding(.bottom, 6)
    }
}

struct ReferencePhase: View {
    @EnvironmentObject var m: AppModel
    var body: some View {
        VStack(spacing: 0) {
            Text(L.t("Les images que le calcul a réellement lues (vues recadrées, fond retiré). Si une vue est mal découpée ou en perspective, tout le reste en hérite.", "The images the calculation actually read (cropped views, background removed). If a view is badly cut or in perspective, everything after inherits it."))
                .font(.caption).foregroundStyle(.secondary).padding(.horizontal, 14).padding(.vertical, 6).frame(maxWidth: .infinity, alignment: .leading)
            if let img = m.referenceImage {
                Image(nsImage: img).resizable().scaledToFit().padding(16).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                Text(L.t("Pas d'image de référence enregistrée pour cette création.", "No reference image stored for this creation.")).foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }
}

struct ShapePhase: View {
    let scene: ModelScene?
    let caption: String
    var body: some View {
        VStack(spacing: 0) {
            Text(caption).font(.caption).foregroundStyle(.secondary).padding(.horizontal, 14).padding(.vertical, 6).frame(maxWidth: .infinity, alignment: .leading)
            if let scene { ViewerView(model: scene) }
            else { Text(L.t("Cette phase n'est pas disponible pour cette création.", "This phase is not available for this creation.")).foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity) }
        }
    }
}

struct ColorPhase: View {
    @EnvironmentObject var m: AppModel
    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Picker("", selection: $m.colorShowsFamilies) {
                    Text(L.t("Lues sur les photos", "Read from photos")).tag(false)
                    Text(L.t("Regroupées en familles", "Grouped into families")).tag(true)
                }.pickerStyle(.segmented).labelsHidden().frame(maxWidth: 360)
                Spacer()
            }.padding(.horizontal, 14).padding(.top, 8)
            Text(L.t("Avant regroupement, on voit ce que les photos donnent case par case (ombres comprises). Après, ce que devient la couleur avec la palette de briques ci-dessous.", "Before grouping you see what the photos give cell by cell (shadows included). After, what colour becomes with the brick palette below."))
                .font(.caption).foregroundStyle(.secondary).padding(.horizontal, 14).padding(.vertical, 6).frame(maxWidth: .infinity, alignment: .leading)
            if m.colorShowsFamilies || m.colorScenePhoto == nil, let f = m.colorSceneFamilies { ViewerView(model: f) }
            else if let p = m.colorScenePhoto { ViewerView(model: p) }
            else { Text(L.t("Cette phase n'est pas disponible pour cette création.", "This phase is not available for this creation.")).foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity) }
            Divider()
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 10) {
                    ForEach(m.result?.palette ?? [], id: \.id) { c in
                        let n = m.result?.pieces.filter { $0.colorID == c.id }.count ?? 0
                        HStack(spacing: 6) {
                            RoundedRectangle(cornerRadius: 4).fill(Color(red: Double(c.rgb.r) / 255, green: Double(c.rgb.g) / 255, blue: Double(c.rgb.b) / 255)).frame(width: 20, height: 20)
                                .overlay(RoundedRectangle(cornerRadius: 4).stroke(Color.primary.opacity(0.2)))
                            VStack(alignment: .leading, spacing: 0) {
                                Text(c.name).font(.system(size: 11, weight: .medium))
                                Text("\(n) " + L.t("pièces", "pieces")).font(.system(size: 10)).foregroundStyle(.secondary)
                            }
                        }
                    }
                }.padding(.horizontal, 14).padding(.vertical, 8)
            }
        }
    }
}

/// Écran d'accueil : une grande zone de dépôt tant qu'il n'y a pas de résultat, puis l'aperçu des photos prêtes.
struct Welcome: View {
    @EnvironmentObject var m: AppModel
    @State private var targeted = false
    var ready: [PhotoSlot] { m.slots.filter { $0.cutout != nil } }

    var body: some View {
        VStack(spacing: 22) {
            Spacer(minLength: 0)
            if case .working(let p, let msg) = m.phase {
                VStack(spacing: 14) {
                    ProgressView(value: p).frame(width: 320)
                    Text(msg).foregroundStyle(.secondary)
                    Button(L.t("Annuler", "Cancel")) { m.cancelGeneration() }
                }
            } else if !ready.isEmpty {
                HStack(spacing: 16) {
                    ForEach(ready) { s in
                        VStack(spacing: 6) {
                            if let c = s.cutout { Image(nsImage: c).resizable().scaledToFit().frame(maxHeight: 260).padding(12).cardBackground() }
                            Text(s.title).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }.padding(.horizontal, 30)
                Text(L.t("Tout est prêt. Cliquez sur « Générer le plan ».", "All set. Click “Generate the plan”.")).font(.system(size: 22, weight: .bold, design: .rounded))
                Text(L.t("Réglez la taille à gauche si besoin. La génération prend quelques minutes avec le réseau, quelques secondes sans.",
                         "Adjust the size on the left if needed. Generation takes a few minutes with the network, a few seconds without."))
                    .font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: 420)
            } else {
                VStack(spacing: 18) {
                    ZStack {
                        Circle().fill(Theme.accent.opacity(0.14)).frame(width: 124, height: 124)
                        Circle().fill(Theme.accent.opacity(0.10)).frame(width: 154, height: 154)
                        IconBadge(symbol: "photo.on.rectangle.angled", tint: Theme.accent, size: 84)
                        brickDot(Theme.yellow, -70, -46); brickDot(Theme.blue, 74, -34); brickDot(Theme.good, -62, 56); brickDot(Theme.purple, 70, 52)
                    }.scaleEffect(targeted ? 1.08 : 1).animation(.spring(response: 0.35, dampingFraction: 0.6), value: targeted)
                    Text(L.t("Déposez vos photos ici", "Drop your photos here")).font(.system(size: 32, weight: .heavy, design: .rounded))
                    Text(L.t("Une photo d'un objet ou d'un personnage, sur fond uni de préférence.\nPlusieurs vues (face, côté, dos) donnent un résultat plus fidèle.",
                             "A photo of an object or a character, preferably on a plain background.\nSeveral views (front, side, back) give a more faithful result."))
                        .multilineTextAlignment(.center).foregroundStyle(.secondary).font(.system(size: 14)).fixedSize(horizontal: false, vertical: true).frame(maxWidth: 520)
                    HStack(spacing: 12) {
                        Button { m.addImages(pickImages()) } label: { Label(L.t("Choisir des photos…", "Choose photos…"), systemImage: "folder.fill").padding(.horizontal, 8).padding(.vertical, 3) }
                            .buttonStyle(PrimaryButtonStyle())
                        Button { m.loadDemo() } label: { Label(L.t("Essayer un exemple", "Try an example"), systemImage: "sparkles").padding(.vertical, 3) }
                            .buttonStyle(SoftButtonStyle(tint: Theme.accent))
                    }.padding(.top, 4)
                }
                .padding(.vertical, 40).padding(.horizontal, 64)
                .background(ZStack {
                    RoundedRectangle(cornerRadius: 28, style: .continuous).fill(Color(nsColor: .controlBackgroundColor).opacity(targeted ? 0.95 : 0.8))
                    StudPattern(tint: Theme.accent, spacing: 30).clipShape(RoundedRectangle(cornerRadius: 28, style: .continuous))
                })
                .overlay(RoundedRectangle(cornerRadius: 28, style: .continuous).strokeBorder(targeted ? AnyShapeStyle(Theme.accentGradient) : AnyShapeStyle(Theme.accent.opacity(0.3)), style: StrokeStyle(lineWidth: targeted ? 3 : 2, dash: [10, 8])))
                .shadow(color: Theme.accent.opacity(targeted ? 0.3 : 0.1), radius: 22, y: 8)
                if !m.library.entries.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack { Text(L.t("Reprendre une création", "Pick up a creation")).font(.system(size: 13, weight: .semibold, design: .rounded)).foregroundStyle(.secondary); Spacer()
                            Button(L.t("Tout voir", "See all")) { m.showLibrary = true }.buttonStyle(.link).font(.caption) }
                        HStack(spacing: 10) {
                            ForEach(m.library.entries.prefix(4)) { e in
                                Button { m.openFromLibrary(e) } label: {
                                    VStack(spacing: 4) {
                                        ZStack { Rectangle().fill(Theme.purple.opacity(0.10)); if let img = NSImage(contentsOf: m.library.thumbnailURL(e)) { Image(nsImage: img).resizable().scaledToFit().padding(4) } }
                                            .frame(width: 96, height: 80).clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous)).overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Theme.purple.opacity(0.25))).shadow(color: .black.opacity(0.08), radius: 4, y: 2)
                                        Text(e.title).font(.caption2).lineLimit(1).frame(width: 96)
                                    }
                                }.buttonStyle(.plain)
                            }
                        }
                    }.frame(maxWidth: 460, alignment: .leading)
                }
                HStack(spacing: 26) {
                    stepHint("1", L.t("Photos", "Photos"), "photo")
                    Image(systemName: "chevron.right").foregroundStyle(.tertiary)
                    stepHint("2", L.t("Taille", "Size"), "ruler")
                    Image(systemName: "chevron.right").foregroundStyle(.tertiary)
                    stepHint("3", L.t("Plan de briques", "Brick plan"), "cube")
                }
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(30)
        .onDrop(of: [.fileURL], isTargeted: $targeted) { providers in
            var urls = [URL](); let group = DispatchGroup()
            for p in providers { group.enter(); _ = p.loadObject(ofClass: URL.self) { u, _ in if let u { urls.append(u) }; group.leave() } }
            group.notify(queue: .main) { Task { @MainActor in m.addImages(urls.sorted { $0.lastPathComponent < $1.lastPathComponent }) } }
            return true
        }
    }

    func stepHint(_ n: String, _ t: String, _ icon: String) -> some View {
        let c: Color = n == "1" ? Theme.accent : n == "2" ? Theme.blue : Theme.purple
        return HStack(spacing: 8) {
            IconBadge(symbol: icon, tint: c, size: 26)
            Text(t).font(.system(size: 13, weight: .semibold, design: .rounded)).foregroundStyle(.primary.opacity(0.75))
        }
    }

    func brickDot(_ c: Color, _ x: CGFloat, _ y: CGFloat) -> some View {
        RoundedRectangle(cornerRadius: 5, style: .continuous).fill(Theme.gradient(c)).frame(width: 18, height: 18).offset(x: x, y: y).shadow(color: c.opacity(0.4), radius: 4, y: 2)
    }
}

struct Stats: View {
    @EnvironmentObject var m: AppModel
    let r: LegoModel
    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) { HStack(spacing: 8) {
            Chip(value: "\(r.pieces.count)", label: L.t("pièces", "pieces"), tint: Theme.accent, icon: "cube.fill")
            Chip(value: "\(r.nx)×\(r.nz)", label: L.t("tenons", "studs"), tint: Theme.blue, icon: "square.grid.3x3.fill")
            Chip(value: String(format: "%.1f cm", Double(r.nl) * 0.32), label: L.t("hauteur", "height"), tint: Theme.purple, icon: "ruler")
            Chip(value: "\(r.report.score) %", label: L.t("solidité", "sturdiness"), tint: r.report.score >= 90 ? Theme.good : Theme.warn, icon: "shield")
            if let f = m.fidelity {
                let good = f.shape >= 0.88 && f.wrong < 25, bad = f.shape < 0.75 || f.wrong > 40
                Chip(value: "\(Int(f.shape * 100)) %", label: L.t("fidélité", "fidelity"), tint: bad ? Theme.bad : good ? Theme.good : Theme.warn, icon: "photo")
                    .help(L.t("Concordance de forme avec les photos ; couleurs très fausses : \(Int(f.wrong)) %", "Shape agreement with the photos; badly wrong colours: \(Int(f.wrong)) %"))
            }
            Spacer(minLength: 0)
        } }
        .help(L.t("\(r.report.bridgesAdded) piliers de liaison ajoutés, \(r.report.islandsRemoved) éléments flottants retirés", "\(r.report.bridgesAdded) support columns added, \(r.report.islandsRemoved) floating parts removed"))
    }
}

// MARK: - Visualiseur de couches (façon trancheur d'imprimante 3D)

struct LayersView: View {
    @EnvironmentObject var m: AppModel
    let scene: ModelScene
    @State private var speed = 2.0
    let timer = Timer.publish(every: 0.05, on: .main, in: .common).autoconnect()
    @State private var acc = 0.0

    var body: some View {
        HStack(spacing: 0) {
            VStack(spacing: 0) {
                ViewerView(model: scene).frame(maxWidth: .infinity, maxHeight: .infinity)
                controls.padding(12).cardBackground().padding(.horizontal, 14).padding(.bottom, 12)
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
            stepPanel.frame(width: 262).cardBackground().padding(.vertical, 14).padding(.trailing, 14)
        }
        .onAppear { refresh() }
        .onChange(of: m.currentStep) { _, _ in refresh() }
        .onChange(of: m.showOnlyCurrent) { _, _ in refresh() }
        .onReceive(timer) { _ in
            guard m.playing else { return }
            acc += 0.05 * speed
            if acc >= 1 {
                acc = 0
                if m.currentStep < m.steps.count - 1 { m.currentStep += 1 } else { m.playing = false }
            }
        }
    }

    var controls: some View {
        VStack(spacing: 8) {
        HStack(spacing: 12) {
            Button { m.currentStep = max(0, m.currentStep - 1) } label: { Image(systemName: "backward.frame.fill").foregroundStyle(Theme.accent) }.buttonStyle(.plain)
            Button {
                if !m.playing && m.currentStep >= m.steps.count - 1 { m.currentStep = 0 }
                m.playing.toggle()
            } label: { Image(systemName: m.playing ? "pause.fill" : "play.fill").foregroundStyle(.white).frame(width: 36, height: 36).background(Circle().fill(Theme.accentGradient)).shadow(color: Theme.accent.opacity(0.4), radius: 6, y: 2) }.buttonStyle(.plain)
            Button { m.currentStep = min(m.steps.count - 1, m.currentStep + 1) } label: { Image(systemName: "forward.frame.fill").foregroundStyle(Theme.accent) }.buttonStyle(.plain)
            Slider(value: Binding(get: { Double(m.currentStep) }, set: { m.currentStep = Int($0.rounded()) }), in: 0...Double(max(1, m.steps.count - 1)))
            Text("\(m.currentStep + 1) / \(m.steps.count)").font(.system(size: 13, weight: .bold, design: .rounded)).monospacedDigit().frame(width: 76)
        }
        HStack(spacing: 12) {
            Text(L.t("Vitesse", "Speed")).font(.caption).foregroundStyle(.secondary)
            Picker("", selection: $speed) { Text("×1").tag(1.0); Text("×2").tag(2.0); Text("×5").tag(5.0); Text("×10").tag(10.0) }.labelsHidden().frame(width: 64)
            Toggle(L.t("Couche seule", "Layer only"), isOn: $m.showOnlyCurrent).toggleStyle(.checkbox)
            Spacer()
        }
        }
    }

    var stepPanel: some View {
        VStack(alignment: .leading, spacing: 8) {
            if m.steps.indices.contains(m.currentStep) {
                let s = m.steps[m.currentStep]
                Text(L.t("Étape \(s.index + 1)", "Step \(s.index + 1)")).font(.system(size: 22, weight: .heavy, design: .rounded)).foregroundStyle(Theme.accentGradient)
                Text(L.t("Couche \(s.layer + 1)", "Layer \(s.layer + 1)") + (s.parts > 1 ? " · \(s.part)/\(s.parts)" : "")
                     + " — " + L.t("\(s.pieceIDs.count) pièces", "\(s.pieceIDs.count) pieces")).font(.caption).foregroundStyle(.secondary)
                Divider()
                ScrollView { VStack(alignment: .leading, spacing: 6) { ForEach(m.partsOfCurrentStep()) { PartRow(line: $0) } } }
            }
        }.padding(12).frame(maxHeight: .infinity, alignment: .top)
    }

    func refresh() { scene.apply(step: m.currentStep, display: m.showOnlyCurrent ? .currentOnly : .cumulative, highlight: true) }
}

struct PartRow: View {
    let line: PartLine
    var body: some View {
        HStack(spacing: 10) {
            RoundedRectangle(cornerRadius: 7, style: .continuous).fill(swatch(line.rgb)).frame(width: 26, height: 26)
                .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(.white.opacity(0.5)))
                .shadow(color: swatch(line.rgb).opacity(0.45), radius: 3, y: 1)
            Text("\(line.quantity)×").font(.system(size: 14, weight: .heavy, design: .rounded)).monospacedDigit().frame(minWidth: 34, alignment: .leading)
            VStack(alignment: .leading, spacing: 0) {
                Text(line.name).font(.system(size: 13, weight: .medium))
                Text("\(line.ref) · \(line.colorName)" + (line.elementID.isEmpty ? "" : " · #\(line.elementID)")).font(.caption2).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
    }
}

struct PartsView: View {
    @EnvironmentObject var m: AppModel
    var body: some View {
        ScrollView {
            LazyVStack(spacing: 6) {
                ForEach(m.parts) { PartRow(line: $0).padding(.horizontal, 12).padding(.vertical, 7).cardBackground() }
            }.padding(16)
        }
    }
}

struct DetectedPhase: View {
    @EnvironmentObject var m: AppModel
    var body: some View {
        VStack(spacing: 0) {
            if m.rawCellsScene != nil && m.volumeScene != nil {
                HStack {
                    Picker("", selection: $m.detectedShowsCells) {
                        Text(L.t("Fin (réseau)", "Fine (network)")).tag(false)
                        Text(L.t("À la résolution des briques", "At brick resolution")).tag(true)
                    }.pickerStyle(.segmented).labelsHidden().frame(maxWidth: 360)
                    Spacer()
                }.padding(.horizontal, 14).padding(.top, 8)
            }
            Text(m.detectedShowsCells
                 ? L.t("La même peau détectée, déjà convertie en cases de brique (8 × 8 × 3,2 mm), avant comblement, symétrie et couleurs. À comparer avec la phase 3 : tout écart vient de mes corrections.", "The same detected skin, converted to brick cells (8 × 8 × 3.2 mm), before closing, symmetry and colours. Compare with phase 3: any difference comes from my corrections.")
                 : L.t("Ce que le réseau 3D a détecté à partir des photos, en gris pour ne juger que la forme. Si c'est déjà faux ici, le défaut vient de la détection.", "What the 3D network detected from the photos, in grey so only the shape is judged. If it is already wrong here, the defect comes from detection."))
                .font(.caption).foregroundStyle(.secondary).padding(.horizontal, 14).padding(.vertical, 6).frame(maxWidth: .infinity, alignment: .leading)
            if m.detectedShowsCells, let c = m.rawCellsScene { ViewerView(model: c) }
            else if let v = m.volumeScene { ViewerView(model: v) }
            else { Text(L.t("Cette phase n'est pas disponible pour cette création.", "This phase is not available for this creation.")).foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity) }
        }
    }
}
