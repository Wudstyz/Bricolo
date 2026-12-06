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
    case preview, layers, parts
    var id: String { rawValue }
    var label: String {
        switch self { case .preview: return L.t("Aperçu 3D", "3D preview"); case .layers: return L.t("Couches", "Layers"); case .parts: return L.t("Pièces", "Parts") }
    }
}

enum Phase: Equatable { case idle, working(Double, String), done, failed(String) }

@MainActor
final class AppModel: ObservableObject {
    let db: PartsDatabase?
    @Published var slots = [0, 90, 180, 270].map { PhotoSlot(id: $0) }
    @Published var scaleMode: ScaleMode = .studs
    @Published var scaleValue = 40.0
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
    @Published var tab: ResultTab = .preview
    @Published var currentStep = 0
    @Published var playing = false
    @Published var showOnlyCurrent = false
    @Published var statusMessage: String?

    init() {
        db = try? PartsDatabase()
        // Mode démonstration pour la vérification : BRICOLO_DEMO=1 [BRICOLO_TAB=layers|parts]
        if ProcessInfo.processInfo.environment["BRICOLO_DEMO"] != nil || ProcessInfo.processInfo.environment["BRICOLO_PHOTO"] != nil || ProcessInfo.processInfo.environment["BRICOLO_SHEET"] != nil {
            Task { @MainActor in
                if let sh = ProcessInfo.processInfo.environment["BRICOLO_SHEET"] {
                    self.importSheet(url: URL(fileURLWithPath: sh))
                    self.scaleMode = .studs; self.scaleValue = Double(ProcessInfo.processInfo.environment["BRICOLO_STUDS"] ?? "") ?? 24
                } else if let ph = ProcessInfo.processInfo.environment["BRICOLO_PHOTO"] {
                    self.loadURL(URL(fileURLWithPath: ph), slot: 0)
                    self.scaleMode = .studs; self.scaleValue = Double(ProcessInfo.processInfo.environment["BRICOLO_STUDS"] ?? "") ?? 28
                    if ProcessInfo.processInfo.environment["BRICOLO_PALETTE"] == "complete" { self.lego.palette = .complete }
                } else { self.loadDemo() }
                try? await Task.sleep(nanoseconds: 2_500_000_000)
                self.generate()
                while !(self.phase == .done) { try? await Task.sleep(nanoseconds: 300_000_000) }
                if let out = ProcessInfo.processInfo.environment["BRICOLO_PDF"], let r = self.result, let sc = self.scene, let db = self.db {
                    ManualPDF.write(to: URL(fileURLWithPath: out), model: r, steps: self.steps, parts: self.parts, scene: sc, db: db, steps_: self.steps,
                                    partsOf: { Manual.partsList(for: r, db: db, only: $0) })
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
    func removeImage(slot: Int) {
        sheetImage = nil
        guard let i = slots.firstIndex(where: { $0.id == slot }) else { return }
        slots[i].image = nil; slots[i].silhouette = nil; slots[i].cutout = nil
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
        let ls = lego
        phase = .working(0.02, L.t("Reconstruction du volume", "Rebuilding the volume")); playing = false
        Task.detached(priority: .userInitiated) {
            do {
                var voxOpt: VoxelModel?
                if wantNeural {
                    do {
                        voxOpt = try Reconstructor.reconstructPixal(views: views, settings: rs, runner: pr) { f, msg in
                            Task { @MainActor in self.phase = .working(f * 0.8, msg) }
                        }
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
                let steps = Manual.steps(for: model, maxPieces: ls.maxStepPieces)
                let parts = Manual.partsList(for: model, db: db)
                await MainActor.run {
                    self.result = model; self.steps = steps; self.parts = parts
                    self.scene = ModelScene(model: model, steps: steps, db: db)
                    self.currentStep = max(0, steps.count - 1)
                    self.phase = .done; self.tab = .preview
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
