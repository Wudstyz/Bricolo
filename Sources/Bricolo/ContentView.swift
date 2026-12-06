import SwiftUI
import UniformTypeIdentifiers
import BricoloCore

struct ContentView: View {
    @EnvironmentObject var m: AppModel

    var body: some View {
        HSplitView {
            Sidebar().frame(minWidth: 310, idealWidth: 340, maxWidth: 400)
            Detail().frame(minWidth: 560)
        }
        .frame(minWidth: 960, minHeight: 640)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    Button(L.t("Manuel PDF…", "PDF manual…")) { ExportActions.pdf(m) }
                    Button(L.t("Modèle LDraw (.ldr)…", "LDraw model (.ldr)…")) { ExportActions.ldraw(m) }
                    Button(L.t("Liste des pièces (.csv)…", "Parts list (.csv)…")) { ExportActions.csv(m) }
                } label: { Label(L.t("Exporter", "Export"), systemImage: "square.and.arrow.up") }
                .disabled(m.result == nil)
            }
        }
        .alert(m.statusMessage ?? "", isPresented: Binding(get: { m.statusMessage != nil }, set: { if !$0 { m.statusMessage = nil } })) {
            Button("OK", role: .cancel) {}
        }
    }
}

// MARK: - Colonne de gauche

struct Sidebar: View {
    @EnvironmentObject var m: AppModel
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack(spacing: 10) {
                    Image(systemName: "cube.fill").font(.title).foregroundStyle(Theme.accent)
                    VStack(alignment: .leading) {
                        Text("Bricolo").font(.title2.bold())
                        Text(L.t("De la photo au plan de construction", "From photo to building plan")).font(.caption).foregroundStyle(.secondary)
                    }
                }
                section(L.t("1 · Photos", "1 · Photos")) {
                    LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 10) {
                        ForEach(m.slots) { PhotoSlotView(slot: $0) }
                    }
                    Text(L.t("Une à quatre photos de l'objet sur fond uni, prises de loin. Glissez-déposez ou cliquez.", "One to four photos of the object on a plain background, taken from a distance. Drop or click."))
                        .font(.caption).foregroundStyle(.secondary)
                    Picker(L.t("Détourage", "Cut-out"), selection: $m.segmentation) {
                        Text(L.t("Automatique", "Automatic")).tag(SegmentationMethod.auto)
                        Text(L.t("Fond uni", "Plain background")).tag(SegmentationMethod.plainBackground)
                    }
                    if m.segmentation == .plainBackground {
                        HStack { Text(L.t("Tolérance", "Tolerance")).font(.caption)
                            Slider(value: $m.tolerance, in: 10...120) { editing in if !editing { m.reprocessAll() } } }
                    }
                    SheetDropZone()
                    HStack(spacing: 14) {
                        Button(L.t("Exemple : 2 photos", "Example: 2 photos")) { m.loadDemo() }
                        Button(L.t("Exemple : planche", "Example: sheet")) { m.loadSheetDemo() }
                    }.buttonStyle(.link).font(.caption)
                }
                section(L.t("2 · Échelle", "2 · Scale")) {
                    Picker("", selection: $m.scaleMode) { ForEach(ScaleMode.allCases) { Text($0.label).tag($0) } }.labelsHidden()
                    HStack {
                        Slider(value: $m.scaleValue, in: m.scaleMode == .studs ? 8...64 : 5...120, step: m.scaleMode == .studs ? 1 : 0.5)
                        Text(m.scaleMode == .studs ? "\(Int(m.scaleValue))" : String(format: "%.1f", m.scaleValue)).monospacedDigit().frame(width: 44, alignment: .trailing)
                    }
                    if m.slots.filter({ $0.silhouette != nil }).allSatisfy({ $0.angle % 180 == 0 }) || m.slots.filter({ $0.silhouette != nil }).allSatisfy({ $0.angle % 180 == 90 }) {
                        HStack { Text(L.t("Profondeur", "Depth")).font(.caption)
                            Slider(value: $m.depthPct, in: 20...120); Text("\(Int(m.depthPct)) %").font(.caption).monospacedDigit() }
                    }
                }
                section(L.t("3 · Réglages", "3 · Settings")) {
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
                    if m.pixalReady {
                        Toggle(L.t("Forme devinée par le réseau (Pixal3D)", "Shape inferred by the network (Pixal3D)"), isOn: $m.useNeural)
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
                    Toggle(L.t("Arrondir les volumes", "Round the volumes"), isOn: $m.roundVolumes)
                        .disabled(m.pixalReady && m.useNeural)
                    Picker(L.t("Intérieur", "Inside"), selection: $m.lego.hollow) {
                        Text(L.t("Plein", "Solid")).tag(0); Text(L.t("Creux (coque 1)", "Hollow (shell 1)")).tag(1); Text(L.t("Creux (coque 2)", "Hollow (shell 2)")).tag(2)
                    }
                    Picker(L.t("Taille des pièces", "Piece size"), selection: $m.lego.pieceCap) {
                        Text(L.t("Petites", "Small")).tag(PieceCap.small); Text(L.t("Moyennes", "Medium")).tag(PieceCap.normal); Text(L.t("Grandes", "Large")).tag(PieceCap.large)
                    }
                }
                VStack(alignment: .leading, spacing: 8) {
                    Button { m.generate() } label: {
                        Label(L.t("Générer le plan", "Generate the plan"), systemImage: "wand.and.stars").frame(maxWidth: .infinity).padding(.vertical, 4)
                    }
                    .buttonStyle(.borderedProminent).tint(Theme.accent).controlSize(.large).disabled(!m.canGenerate)
                    switch m.phase {
                    case .working(let p, let msg): ProgressView(value: p) { Text(msg).font(.caption) }
                    case .failed(let e): Text(e).font(.caption).foregroundStyle(.red)
                    default: EmptyView()
                    }
                    if m.db == nil { Text(L.t("Base de pièces introuvable.", "Parts database not found.")).foregroundStyle(.red).font(.caption) }
                }
            }
            .padding(16)
        }
        .background(.background)
    }

    func section<C: View>(_ t: String, @ViewBuilder _ c: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 8) { Text(t).font(.headline); c() }
    }
}

struct SheetDropZone: View {
    @EnvironmentObject var m: AppModel
    @State private var targeted = false
    var body: some View {
        VStack(spacing: 4) {
            HStack {
                Image(systemName: "rectangle.split.3x1")
                Text(L.t("Importer une planche de personnage…", "Import a character sheet…")).font(.callout)
            }
            .frame(maxWidth: .infinity).padding(.vertical, 8)
            .background(RoundedRectangle(cornerRadius: 8).strokeBorder(targeted ? Theme.accent : Color.secondary.opacity(0.5), style: StrokeStyle(lineWidth: 1, dash: [4])))
            .contentShape(Rectangle())
            .onTapGesture {
                let p = NSOpenPanel(); p.allowedContentTypes = [.image]; p.allowsMultipleSelection = false
                if p.runModal() == .OK, let u = p.url { m.importSheet(url: u) }
            }
            .onDrop(of: [.fileURL], isTargeted: $targeted) { providers in
                guard let p = providers.first else { return false }
                _ = p.loadObject(ofClass: URL.self) { url, _ in if let url { Task { @MainActor in m.importSheet(url: url) } } }
                return true
            }
            Text(m.sheetInfo ?? L.t("Une image avec plusieurs vues (face, côté, dos), ou une grille de sprites.", "One image with several views (front, side, back), or a sprite grid."))
                .font(.caption2).foregroundStyle(.secondary).multilineTextAlignment(.center)
        }
    }
}

struct PhotoSlotView: View {
    @EnvironmentObject var m: AppModel
    let slot: PhotoSlot
    @State private var targeted = false
    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 10).fill(Color.secondary.opacity(0.12))
            if let cut = slot.cutout {
                Image(nsImage: cut).resizable().scaledToFit().padding(6)
            } else if slot.busy {
                ProgressView()
            } else {
                VStack(spacing: 4) { Image(systemName: "photo.badge.plus").font(.title2); Text(slot.title).font(.caption) }.foregroundStyle(.secondary)
            }
            VStack { HStack {
                if slot.cutout != nil { Text(slot.title).font(.caption2.bold()).padding(.horizontal, 6).padding(.vertical, 2).background(.thinMaterial, in: Capsule()) }
                Spacer()
                if slot.image != nil { Button { m.removeImage(slot: slot.id) } label: { Image(systemName: "xmark.circle.fill") }.buttonStyle(.plain).foregroundStyle(.secondary) }
            }; Spacer() }.padding(6)
        }
        .frame(height: 120)
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(targeted ? Theme.accent : .clear, lineWidth: 2))
        .contentShape(Rectangle())
        .onTapGesture { pick() }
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
    func pick() {
        let p = NSOpenPanel(); p.allowedContentTypes = [.image]; p.allowsMultipleSelection = false
        if p.runModal() == .OK, let u = p.url { m.loadURL(u, slot: slot.id) }
    }
}

// MARK: - Colonne de droite

struct Detail: View {
    @EnvironmentObject var m: AppModel
    var body: some View {
        if let scene = m.scene, let r = m.result {
            VStack(spacing: 0) {
                HStack {
                    Picker("", selection: $m.tab) { ForEach(ResultTab.allCases) { Text($0.label).tag($0) } }.pickerStyle(.segmented).frame(maxWidth: 340)
                    Spacer()
                    Stats(r: r)
                }.padding(10)
                Divider()
                switch m.tab {
                case .preview: ViewerView(model: scene).onAppear { scene.apply(step: 0, display: .all, highlight: false) }
                case .layers: LayersView(scene: scene)
                case .parts: PartsView()
                }
            }
        } else {
            VStack(spacing: 14) {
                Image(systemName: "cube.transparent").font(.system(size: 64)).foregroundStyle(.tertiary)
                Text(L.t("Ajoutez une ou deux photos, donnez l'échelle, puis générez le plan.", "Add one or two photos, set the scale, then generate the plan.")).foregroundStyle(.secondary)
                Button(L.t("Essayer avec un exemple", "Try an example")) { m.loadDemo(); m.generate() }
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

struct Stats: View {
    let r: LegoModel
    var body: some View {
        HStack(spacing: 14) {
            stat("\(r.pieces.count)", L.t("pièces", "pieces"))
            stat("\(r.nx)×\(r.nz)", L.t("tenons", "studs"))
            stat(String(format: "%.1f cm", Double(r.nl) * 0.32), L.t("hauteur", "height"))
            stat("\(r.report.score) %", L.t("solidité", "sturdiness"))
            stat("\(r.report.jointStagger) %", L.t("joints décalés", "staggered joints"))
        }
        .help(L.t("\(r.report.bridgesAdded) piliers de liaison ajoutés, \(r.report.islandsRemoved) éléments flottants retirés", "\(r.report.bridgesAdded) support columns added, \(r.report.islandsRemoved) floating parts removed"))
    }
    func stat(_ v: String, _ l: String) -> some View {
        VStack(spacing: 0) { Text(v).font(.callout.bold()).monospacedDigit(); Text(l).font(.caption2).foregroundStyle(.secondary) }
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
                Divider()
                controls.padding(10)
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
            Divider()
            stepPanel.frame(width: 250)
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
            Button { m.currentStep = max(0, m.currentStep - 1) } label: { Image(systemName: "backward.frame.fill") }
            Button {
                if !m.playing && m.currentStep >= m.steps.count - 1 { m.currentStep = 0 }
                m.playing.toggle()
            } label: { Image(systemName: m.playing ? "pause.fill" : "play.fill").frame(width: 18) }
            Button { m.currentStep = min(m.steps.count - 1, m.currentStep + 1) } label: { Image(systemName: "forward.frame.fill") }
            Slider(value: Binding(get: { Double(m.currentStep) }, set: { m.currentStep = Int($0.rounded()) }), in: 0...Double(max(1, m.steps.count - 1)))
            Text("\(m.currentStep + 1) / \(m.steps.count)").monospacedDigit().frame(width: 70)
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
                Text(L.t("Étape \(s.index + 1)", "Step \(s.index + 1)")).font(.title3.bold())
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
        HStack(spacing: 8) {
            RoundedRectangle(cornerRadius: 3).fill(swatch(line.rgb)).frame(width: 18, height: 18).overlay(RoundedRectangle(cornerRadius: 3).stroke(.secondary.opacity(0.4)))
            Text("\(line.quantity)×").monospacedDigit().bold()
            VStack(alignment: .leading, spacing: 0) {
                Text(line.name).font(.callout)
                Text("\(line.ref) · \(line.colorName)" + (line.elementID.isEmpty ? "" : " · #\(line.elementID)")).font(.caption2).foregroundStyle(.secondary)
            }
        }
    }
}

struct PartsView: View {
    @EnvironmentObject var m: AppModel
    var body: some View {
        List(m.parts) { PartRow(line: $0) }
    }
}
