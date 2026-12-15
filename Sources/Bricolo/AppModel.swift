import SwiftUI
import AppKit
import BricoloCore

struct PhotoSlot: Identifiable {
    let id: Int          // angle
    var angle: Int { id }
    var title: String {
        switch id { case 0: return L.t("Face", "Front"); case 90: return L.t("Côté droit", "Right side")
        case 180: return L.t("Dos", "Back"); default: return L.t("Côté gauche", "Left side") }
    }
    var image: CGImage?
    var silhouette: Silhouette?
    var cutout: NSImage?
    var busy = false
}

enum ScaleMode: String, CaseIterable, Identifiable {
    case studs, heightCM, widthCM
    var id: String { rawValue }
    var label: String {
        switch self { case .studs: return L.t("Largeur en tenons", "Width in studs"); case .heightCM: return L.t("Hauteur réelle (cm)", "Real height (cm)")
        case .widthCM: return L.t("Largeur réelle (cm)", "Real width (cm)") }
    }
}

enum ResultTab: String, CaseIterable, Identifiable {
    case reference, volume, corrected, colors, preview, layers, parts
    var id: String { rawValue }
    /// Les cinq phases du calcul, dans l'ordre ; couches et pièces sont des vues de la dernière.
    static let phases: [ResultTab] = [.reference, .volume, .corrected, .colors, .preview]
    var isBrickPhase: Bool { self == .preview || self == .layers || self == .parts }
    var label: String {
        switch self {
        case .reference: return L.t("Référence", "Reference")
        case .volume: return L.t("3D détectée", "Detected 3D")
        case .corrected: return L.t("3D corrigée", "Corrected 3D")
        case .colors: return L.t("Couleurs", "Colours")
        case .preview: return L.t("Briques", "Bricks")
        case .layers: return L.t("Couches", "Layers")
        case .parts: return L.t("Pièces", "Parts")
        }
    }
    var symbol: String {
        switch self {
        case .reference: return "photo"
        case .volume: return "cube.transparent"
        case .corrected: return "cube"
        case .colors: return "paintpalette"
        case .preview, .layers, .parts: return "square.grid.3x3.fill"
        }
    }
}

enum Phase: Equatable { case idle, working(Double, String), done, failed(String) }

@MainActor
final class AppModel: ObservableObject {
    let db: PartsDatabase?
    @Published var slots = [0, 90, 180, 270].map { PhotoSlot(id: $0) }
    @Published var scaleMode: ScaleMode = .studs
    @Published var scaleValue = 40.0
    /// Vrai tant que l'utilisateur n'a pas touché au curseur : la taille suit alors le conseil calculé sur l'image.
    @Published var sizeIsAuto = true
    @Published var depthPct = 60.0
    @Published var roundVolumes = true
    @Published var useNeural = true
    var pixalViewCount: Int { Set(usableViews.map { $0.angle }).isSuperset(of: [0, 90, 180, 270]) ? 4 : 1 }
    var pixalPack: PixalInstall.Pack { PixalInstall.pack(forViews: pixalViewCount) }
    var pixalReady: Bool { PixalInstall.isReady(forViews: pixalViewCount) }
    var pixalHelperPresent: Bool { PixalInstall.helper != nil }
    var pixalPitch: String {
        guard pixalHelperPresent else { return L.t("Réseau 3D non installé : volume déduit des silhouettes (voir le README).", "3D network not installed: volume inferred from silhouettes (see the README).") }
        let gb = String(format: "%.1f", Double(pixalPack.totalBytes) / 1e9)
        return L.t("Un réseau 3D (Pixal3D, MIT) devine la forme complète, éventails et ailes compris. Poids à télécharger une seule fois : \(gb) Go (\(pixalPack.title)).",
                   "A 3D network (Pixal3D, MIT) infers the full shape, fans and wings included. Weights are downloaded once: \(gb) GB (\(pixalPack.title)).")
    }
    @Published var installing: (Double, String)? = nil
    @Published var installError: String? = nil
    private var runner: PixalRunner?
    func installPixal() {
        let pack = pixalPack
        installError = nil; installing = (0, "")
        Task {
            do {
                try await PixalInstall.download(pack) { f, name in Task { @MainActor in self.installing = (f, name) } }
                installing = nil
            } catch { installing = nil; installError = error.localizedDescription }
        }
    }
    func cancelGeneration() { runner?.cancel() }
    @Published var segmentation: SegmentationMethod = .auto { didSet { if oldValue != segmentation { reprocessAll() } } }
    @Published var tolerance = 48.0
    @Published var lego = LegoSettings()
    @Published var phase: Phase = .idle
    @Published var result: LegoModel?
    @Published var steps: [BuildStep] = []
    @Published var parts: [PartLine] = []
    @Published var scene: ModelScene?
    @Published var volumeScene: ModelScene?
    /// Volume après comblement, symétrie et couleurs : ce qui part vers la conversion en briques.
    @Published var volumeFinalScene: ModelScene?
    @Published var rawCellsScene: ModelScene?
    @Published var detectedShowsCells = false
    @Published var colorScenePhoto: ModelScene?
    @Published var colorSceneFamilies: ModelScene?
    @Published var colorShowsFamilies = true
    @Published var referenceImage: NSImage?
    @Published var voxels: VoxelModel?
    @Published var advice: DetailAdvisor.Advice?
    let library = Library()
    /// Vrai : la colonne de droite montre la bibliothèque des créations enregistrées.
    @Published var showLibrary = false
    // Onglet « Modèle 3D » : fichier importé, réglages, aperçu
    @Published var showMesh = false
    @Published var meshName: String?
    @Published var meshData: Mesh?
    @Published var meshScene: ModelScene?
    @Published var meshOptions = MeshVoxelOptions()
    @Published var meshColor = NSColor(srgbRed: 0.78, green: 0.78, blue: 0.80, alpha: 1)
    @Published var meshNeedsTexture = false
    @Published var meshShowsResult = false
    var meshURL: URL?
    var meshTextureURL: URL?
    @Published var showNotices = false
    /// Fidélité du plan aux photos de départ (mesurée à chaque génération) : forme 0…1, part de cases de couleur très fausse.
    @Published var fidelity: (shape: Double, wrong: Double)?
    @Published var tab: ResultTab = .preview
    @Published var currentStep = 0
    @Published var playing = false
    @Published var showOnlyCurrent = false
    @Published var statusMessage: String?

    init() {
        db = try? PartsDatabase()
        // Mode démonstration pour la vérification : BRICOLO_DEMO=1 [BRICOLO_TAB=layers|parts]
        if ProcessInfo.processInfo.environment["BRICOLO_DEMO"] != nil || ProcessInfo.processInfo.environment["BRICOLO_VIEWS"] != nil || ProcessInfo.processInfo.environment["BRICOLO_PHOTO"] != nil || ProcessInfo.processInfo.environment["BRICOLO_SHEET"] != nil || ProcessInfo.processInfo.environment["BRICOLO_MESH"] != nil {
            Task { @MainActor in
                if let vs = ProcessInfo.processInfo.environment["BRICOLO_VIEWS"] {
                    for (i, f) in vs.split(separator: ",").enumerated() where i < 4 { self.loadURL(URL(fileURLWithPath: String(f)), slot: i) }
                    self.scaleMode = .studs; self.scaleValue = Double(ProcessInfo.processInfo.environment["BRICOLO_STUDS"] ?? "") ?? 40
                } else if let mh = ProcessInfo.processInfo.environment["BRICOLO_MESH"] {
                    self.loadMesh(URL(fileURLWithPath: mh))
                    self.meshOptions.studs = Int(ProcessInfo.processInfo.environment["BRICOLO_STUDS"] ?? "") ?? 48
                    if let u = ProcessInfo.processInfo.environment["BRICOLO_UP"] { self.meshOptions.up = MeshUp(rawValue: u) ?? .y }
                    if let y = ProcessInfo.processInfo.environment["BRICOLO_YAW"].flatMap(Int.init) { self.meshOptions.yawQuarter = y }
                    if let c = ProcessInfo.processInfo.environment["BRICOLO_MESHCOLOR"]?.split(separator: ",").compactMap({ Double($0) }), c.count == 3 { self.meshColor = NSColor(srgbRed: c[0] / 255, green: c[1] / 255, blue: c[2] / 255, alpha: 1) }
                    self.rebuildMeshPreview()
                } else if let sh = ProcessInfo.processInfo.environment["BRICOLO_SHEET"] {
                    self.importSheet(url: URL(fileURLWithPath: sh))
                    self.scaleMode = .studs; self.scaleValue = Double(ProcessInfo.processInfo.environment["BRICOLO_STUDS"] ?? "") ?? 24
                } else if let ph = ProcessInfo.processInfo.environment["BRICOLO_PHOTO"] {
                    self.loadURL(URL(fileURLWithPath: ph), slot: 0)
                    self.scaleMode = .studs; self.scaleValue = Double(ProcessInfo.processInfo.environment["BRICOLO_STUDS"] ?? "") ?? 28
                    if ProcessInfo.processInfo.environment["BRICOLO_PALETTE"] == "complete" { self.lego.palette = .complete }
                } else { self.loadDemo(); if let st = ProcessInfo.processInfo.environment["BRICOLO_STUDS"].flatMap(Double.init) { self.scaleValue = st } }
                try? await Task.sleep(nanoseconds: 2_500_000_000)
                if self.meshData != nil, ProcessInfo.processInfo.environment["BRICOLO_MESHONLY"] != nil { self.showMesh = true; return }
                if self.meshData != nil { self.generateFromMesh() } else { self.generate() }
                while !(self.phase == .done) { try? await Task.sleep(nanoseconds: 300_000_000) }
                if let out = ProcessInfo.processInfo.environment["BRICOLO_PDF"], let r = self.result, let sc = self.scene, let db = self.db {
                    ManualPDF.write(to: URL(fileURLWithPath: out), model: r, steps: self.steps, parts: self.parts, scene: sc, db: db, steps_: self.steps,
                                    partsOf: { Manual.partsList(for: r, db: db, only: $0) })
                    exit(0)
                }
                if let dir = ProcessInfo.processInfo.environment["BRICOLO_VOLSHOTS"], let sc = self.volumeScene {
                    var tiles = [NSImage]()
                    for az in [0.0, 90, 180, 270] { sc.orbit(azimuth: az); if let im = sc.snapshot(size: CGSize(width: 500, height: 640)) { tiles.append(im) } }
                    let sheet = NSImage(size: CGSize(width: 2000, height: 640))
                    sheet.lockFocus(); for (i, t) in tiles.enumerated() { t.draw(in: NSRect(x: i * 500, y: 0, width: 500, height: 640)) }; sheet.unlockFocus()
                    if let tiff = sheet.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff), let png = rep.representation(using: .png, properties: [:]) {
                        try? png.write(to: URL(fileURLWithPath: dir))
                    }
                    exit(0)
                }
                if let dir = ProcessInfo.processInfo.environment["BRICOLO_SHOTS"], let sc = self.scene {
                    var tiles = [NSImage]()
                    for az in [0.0, 90, 180, 270] { sc.orbit(azimuth: az); if let im = sc.snapshot(size: CGSize(width: 500, height: 640)) { tiles.append(im) } }
                    let sheet = NSImage(size: CGSize(width: 2000, height: 640))
                    sheet.lockFocus(); for (i, t) in tiles.enumerated() { t.draw(in: NSRect(x: i * 500, y: 0, width: 500, height: 640)) }; sheet.unlockFocus()
                    if let tiff = sheet.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff), let png = rep.representation(using: .png, properties: [:]) {
                        try? png.write(to: URL(fileURLWithPath: dir))
                    }
                    exit(0)
                }
                if let az = ProcessInfo.processInfo.environment["BRICOLO_AZ"].flatMap(Double.init) { self.scene?.orbit(azimuth: az) }
                if let t = ProcessInfo.processInfo.environment["BRICOLO_TAB"], let tab = ResultTab(rawValue: t) { self.tab = tab }
                if let st = ProcessInfo.processInfo.environment["BRICOLO_STEP"], let n = Int(st) { self.currentStep = min(n, self.steps.count - 1) }
            }
        }
    }

    var usableViews: [PhotoView] {
        slots.compactMap { s in s.silhouette.map { PhotoView(silhouette: $0, angle: s.angle) } }
    }
    var canGenerate: Bool { db != nil && !usableViews.isEmpty && phase != .working(0, "") && !isWorking }
    var isWorking: Bool { if case .working = phase { return true }; return false }

    // MARK: photos
    func setImage(_ img: CGImage, slot: Int) {
        guard let i = slots.firstIndex(where: { $0.id == slot }) else { return }
        slots[i].image = img
        process(index: i)
    }
    /// Dépose plusieurs images d'un coup : elles remplissent les emplacements libres dans l'ordre face, droite, dos, gauche.
    func addImages(_ urls: [URL]) {
        var free = slots.filter { $0.image == nil && $0.cutout == nil }.map { $0.id }
        for u in urls {
            guard !free.isEmpty else { statusMessage = L.t("Les quatre emplacements sont pleins.", "All four slots are full."); return }
            loadURL(u, slot: free.removeFirst())
        }
    }
    func removeImage(slot: Int) {
        sheetImage = nil; sheetInfo = nil
        guard let i = slots.firstIndex(where: { $0.id == slot }) else { return }
        slots[i].image = nil; slots[i].silhouette = nil; slots[i].cutout = nil
        updateAdvice()
    }
    /// Repart d'une scène propre : photos, planche et résultat.
    func clearAll() {
        cancelGeneration()
        sheetImage = nil; sheetInfo = nil; statusMessage = nil
        for i in slots.indices { slots[i].image = nil; slots[i].silhouette = nil; slots[i].cutout = nil }
        advice = nil; sizeIsAuto = true; fidelity = nil
        result = nil; steps = []; parts = []; scene = nil; currentStep = 0; playing = false; phase = .idle
    }
    func loadURL(_ url: URL, slot: Int) {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
              let opts = Optional([kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                                   kCGImageSourceThumbnailMaxPixelSize: 1600] as CFDictionary),
              let img = CGImageSourceCreateThumbnailAtIndex(src, 0, opts) else { statusMessage = L.t("Image illisible", "Unreadable image"); return }
        setImage(img, slot: slot)
    }
    func reprocessAll() {
        for i in slots.indices where slots[i].image != nil { process(index: i) }
        if let sheet = sheetImage { importSheet(sheet) }
    }

    // MARK: planches de personnage
    private var sheetImage: CGImage?
    @Published var sheetInfo: String?

    func importSheet(url: URL) {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
              let img = CGImageSourceCreateThumbnailAtIndex(src, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                                                                      kCGImageSourceThumbnailMaxPixelSize: 3000] as CFDictionary) else { statusMessage = L.t("Image illisible", "Unreadable image"); return }
        importSheet(img)
    }

    /// Découpe la planche en vues (face, côté, dos…) et les place dans les emplacements.
    func importSheet(_ img: CGImage) {
        sheetImage = img
        let method = segmentation, tol = tolerance
        for i in slots.indices { slots[i].busy = true }
        Task.detached(priority: .userInitiated) {
            let res = Segmenter.sheetImport(from: img, method: method, tolerance: tol)
            let angles = SheetLayout.assignAngles(res.silhouettes, isGrid: res.isGrid)
            let cuts = res.silhouettes.map { $0.cutoutImage().map { NSImage(cgImage: $0, size: NSSize(width: $0.width, height: $0.height)) } }
            await MainActor.run {
                for i in self.slots.indices { self.slots[i].busy = false; self.slots[i].image = nil; self.slots[i].silhouette = nil; self.slots[i].cutout = nil }
                if res.silhouettes.isEmpty { self.statusMessage = L.t("Aucune vue détectée sur la planche.", "No view found on the sheet."); self.sheetInfo = nil; return }
                for (k, a) in angles.enumerated() {
                    if let i = self.slots.firstIndex(where: { $0.id == a }) { self.slots[i].silhouette = res.silhouettes[k]; self.slots[i].cutout = cuts[k] }
                }
                self.updateAdvice()
                self.sheetInfo = L.t("\(angles.count) vues détectées" + (res.isGrid ? " (grille : 1re image de chaque ligne)" : ""),
                                     "\(angles.count) views found" + (res.isGrid ? " (grid: first frame of each row)" : ""))
            }
        }
    }

    /// Échange deux vues (si l'ordre deviné ne convient pas).
    func swapSlots(_ a: Int, _ b: Int) {
        guard let i = slots.firstIndex(where: { $0.id == a }), let j = slots.firstIndex(where: { $0.id == b }), i != j else { return }
        let (img, sil, cut) = (slots[i].image, slots[i].silhouette, slots[i].cutout)
        slots[i].image = slots[j].image; slots[i].silhouette = slots[j].silhouette; slots[i].cutout = slots[j].cutout
        slots[j].image = img; slots[j].silhouette = sil; slots[j].cutout = cut
    }

    func loadSheetDemo() {
        importSheet(DemoImages.rocketSheet())
        scaleMode = .studs; scaleValue = 20
    }
    /// Recalcule le conseil de résolution d'après la vue de face (ou la première vue disponible).
    /// Construit les vues des phases intermédiaires à partir du volume.
    func loadPhases(_ v: VoxelModel?) {
        voxels = v
        guard let v else { volumeScene = nil; volumeFinalScene = nil; rawCellsScene = nil; colorScenePhoto = nil; colorSceneFamilies = nil; return }
        volumeScene = v.shell.isEmpty ? nil : ModelScene(volume: v, neutral: true)
        volumeFinalScene = ModelScene(voxels: v, colors: .neutral)
        rawCellsScene = v.rawFilled.count == v.filled.count ? ModelScene(voxels: v, colors: .rawCells) : nil
        colorScenePhoto = v.rgbPhoto.count == v.rgb.count ? ModelScene(voxels: v, colors: .photo) : nil
        colorSceneFamilies = ModelScene(voxels: v, colors: .families)
    }
    /// Les vues utilisées côte à côte, telles que le calcul les a lues.
    static func referenceImage(from views: [PhotoView]) -> NSImage? {
        let vs = views.sorted { $0.angle < $1.angle }
        let h = 360
        var tiles = [(CGImage, Int)]()
        for v in vs {
            let sil = v.silhouette
            guard sil.width > 0, sil.height > 0, sil.rgba.count >= sil.width * sil.height * 4,
                  let ctx = CGContext(data: nil, width: sil.width, height: sil.height, bitsPerComponent: 8, bytesPerRow: sil.width * 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
                  let dst = ctx.data else { continue }
            sil.rgba.withUnsafeBytes { dst.copyMemory(from: $0.baseAddress!, byteCount: sil.width * sil.height * 4) }
            guard let img = ctx.makeImage() else { continue }
            tiles.append((img, max(1, sil.width * h / sil.height)))
        }
        guard !tiles.isEmpty else { return nil }
        let gap = 12, total = tiles.reduce(0) { $0 + $1.1 } + gap * (tiles.count - 1)
        let out = NSImage(size: NSSize(width: total, height: h))
        out.lockFocus()
        NSColor.white.setFill(); NSRect(x: 0, y: 0, width: total, height: h).fill()
        var x = 0
        for (img, w) in tiles { NSImage(cgImage: img, size: NSSize(width: w, height: h)).draw(in: NSRect(x: x, y: 0, width: w, height: h)); x += w + gap }
        out.unlockFocus()
        return out
    }
    /// Rouvre une création enregistrée, sans refaire de calcul.
    func openFromLibrary(_ e: LibraryEntry) {
        guard let db, let model = library.model(for: e, db: db) else {
            statusMessage = L.t("Cette création ne peut pas être rouverte (base de pièces différente).", "This creation can't be reopened (different parts database).")
            return
        }
        cancelGeneration()
        let steps = Manual.steps(for: model, maxPieces: lego.maxStepPieces)
        result = model; self.steps = steps; parts = Manual.partsList(for: model, db: db)
        scene = ModelScene(model: model, steps: steps, db: db)
        loadPhases(library.volume(for: e))
        referenceImage = library.reference(for: e)
        fidelity = e.fidelityShape.map { ($0, e.fidelityWrong ?? 0) }
        currentStep = max(0, steps.count - 1); playing = false
        phase = .done; tab = .preview; showLibrary = false
    }
    func updateAdvice() {
        guard let v = usableViews.first(where: { $0.angle == 0 }) ?? usableViews.first else { advice = nil; return }
        let sil = v.silhouette
        Task.detached(priority: .utility) {
            let a = DetailAdvisor.advise(sil)
            await MainActor.run {
                self.advice = a
                if self.sizeIsAuto, self.scaleMode == .studs, ProcessInfo.processInfo.environment["BRICOLO_STUDS"] == nil {
                    self.scaleValue = Double(min(72, max(32, Int(Double(a.recommendedStuds) * 1.25))))
                }
            }
        }
    }
    func process(index i: Int) {
        guard let img = slots[i].image else { return }
        slots[i].busy = true
        let id = slots[i].id, method = segmentation, tol = tolerance
        Task.detached(priority: .userInitiated) {
            let sil = Segmenter.silhouette(from: img, method: method, tolerance: tol)
            let cut = sil?.cutoutImage().map { NSImage(cgImage: $0, size: NSSize(width: $0.width, height: $0.height)) }
            await MainActor.run {
                guard let k = self.slots.firstIndex(where: { $0.id == id }), self.slots[k].image === img || true else { return }
                self.slots[k].silhouette = sil; self.slots[k].cutout = cut; self.slots[k].busy = false
                self.updateAdvice()
                if sil == nil { self.statusMessage = L.t("Objet non détecté sur la photo « \(self.slots[k].title) ».", "No object found on the “\(self.slots[k].title)” photo.") }
            }
        }
    }
    func loadDemo() {
        setImage(DemoImages.rocket(side: false), slot: 0)
        setImage(DemoImages.rocket(side: true), slot: 90)
        scaleMode = .studs; scaleValue = 20
    }

    // MARK: génération
    func generate() {
        guard let db, !usableViews.isEmpty else { return }
        let views = usableViews
        if ProcessInfo.processInfo.environment["BRICOLO_DEBUG"] != nil, let f = (views.first { $0.angle == 0 } ?? views.first) {
            let a = DetailAdvisor.advise(f.silhouette)
            FileHandle.standardError.write(Data("CONSEIL tenons \(a.recommendedStuds) détail \(String(format: "%.1f", a.smallestDetailPct)) % détails \(a.detailCount)\n".utf8))
        }
        if scaleMode == .studs, let a = advice, scaleValue < Double(a.recommendedStuds) * 0.75 {
            statusMessage = L.t("Attention : \(Int(scaleValue)) tenons, c'est peu pour cette image (conseil : environ \(a.recommendedStuds)). Les petits détails seront approximatifs.",
                                "Note: \(Int(scaleValue)) studs is small for this image (advice: about \(a.recommendedStuds)). Small details will be approximate.")
        }
        var rs = ReconstructionSettings()
        switch scaleMode {
        case .studs: rs.scale = .studsWide(Int(scaleValue))
        case .heightCM: rs.scale = .heightCM(scaleValue)
        case .widthCM: rs.scale = .widthCM(scaleValue)
        }
        rs.depthRatio = depthPct / 100
        rs.roundSections = roundVolumes
        let wantNeural = useNeural && pixalReady
        let pr = PixalRunner(); runner = pr
        var ls = lego
        if let n = ProcessInfo.processInfo.environment["BRICOLO_COLORS"].flatMap(Int.init) { rs.colorClusters = n; ls.paletteSize = n }   // essais
        phase = .working(0.02, L.t("Reconstruction du volume", "Rebuilding the volume")); playing = false
        Task.detached(priority: .userInitiated) {
            do {
                var voxOpt: VoxelModel?
                if wantNeural {
                    do {
                        voxOpt = try Reconstructor.reconstructPixal(views: views, settings: rs, runner: pr, progress: { f, msg in
                            Task { @MainActor in self.phase = .working(f * 0.8, msg) }
                        }, warn: { text in Task { @MainActor in self.statusMessage = text } })
                    } catch PixalError.cancelled {
                        await MainActor.run { self.phase = .idle }
                        return
                    } catch { print("Pixal3D : \(error)"); voxOpt = nil }
                }
                let vox = try voxOpt ?? Reconstructor.reconstruct(views: views, settings: rs)
                if vox.count == 0 { throw ReconstructionError.tooSmall }
                let model = Legolizer.run(model: vox, db: db, settings: ls) { p, msg in
                    Task { @MainActor in self.phase = .working(p, msg) }
                }
                let sc = Reprojection.score(model: model, volume: vox, views: views, db: db)
                let fidShape = sc.isEmpty ? nil : sc.reduce(0) { $0 + $1.iou } / Double(sc.count), fidWrong = sc.isEmpty ? 0 : sc.reduce(0) { $0 + $1.wrongPct } / Double(sc.count)
                if ProcessInfo.processInfo.environment["BRICOLO_DEBUG"] != nil {
                    let line = sc.map { String(format: "%d°: forme %.2f ΔE %.1f faux %.0f%%", $0.angle, $0.iou, $0.deltaE, $0.wrongPct) }.joined(separator: " | ")
                    let mean = sc.isEmpty ? 0 : sc.reduce(0) { $0 + $1.deltaE } / Double(sc.count), mi = sc.isEmpty ? 0 : sc.reduce(0) { $0 + $1.iou } / Double(sc.count), mw = sc.isEmpty ? 0 : sc.reduce(0) { $0 + $1.wrongPct } / Double(sc.count)
                    if let f = Reprojection.shapeFidelity(vox) { FileHandle.standardError.write(Data("FORME3D conservé \(String(format: "%.1f", f.recall * 100)) % inventé \(String(format: "%.1f", f.invented * 100)) %\n".utf8)) }
                    if let d = Reprojection.depth(model: model, volume: vox) { FileHandle.standardError.write(Data("PROF erreur moyenne \(String(format: "%.2f", d.meanCells)) cases, ≥2 cases : \(String(format: "%.1f", d.farPct)) %\n".utf8)) }
                    FileHandle.standardError.write(Data("REPROJ moyenne: forme \(String(format: "%.3f", mi)) ΔE \(String(format: "%.1f", mean)) faux \(String(format: "%.1f", mw)) % — \(line)\n".utf8))
                }
                let steps = Manual.steps(for: model, maxPieces: ls.maxStepPieces)
                let parts = Manual.partsList(for: model, db: db)
                await MainActor.run {
                    self.result = model; self.steps = steps; self.parts = parts
                    self.fidelity = fidShape.map { ($0, fidWrong) }
                    self.scene = ModelScene(model: model, steps: steps, db: db)
                    self.loadPhases(vox)
                    self.referenceImage = AppModel.referenceImage(from: views)
                    self.currentStep = max(0, steps.count - 1)
                    self.phase = .done; self.tab = .preview
                    self.showLibrary = false
                    if ProcessInfo.processInfo.environment["BRICOLO_NOSAVE"] == nil {
                        let entry = self.library.save(model: model, studs: model.nx, fidelity: self.fidelity, thumbnail: self.scene?.snapshot(size: CGSize(width: 460, height: 400)))
                        self.library.saveVolume(vox, id: entry.id); self.library.saveReference(self.referenceImage, id: entry.id)
                    }
                }
            } catch {
                await MainActor.run { self.phase = .failed(L.t("Impossible de reconstruire un volume à partir de ces photos.", "Could not rebuild a volume from these photos.")) }
            }
        }
    }

    func partsOfCurrentStep() -> [PartLine] {
        guard let r = result, let db, steps.indices.contains(currentStep) else { return [] }
        return Manual.partsList(for: r, db: db, only: steps[currentStep].pieceIDs)
    }
    var totalPieces: Int { result?.pieces.count ?? 0 }
}
