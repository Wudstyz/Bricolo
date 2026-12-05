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
    @Published var scaleValue = 24.0
    @Published var depthPct = 60.0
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
        if ProcessInfo.processInfo.environment["BRICOLO_DEMO"] != nil || ProcessInfo.processInfo.environment["BRICOLO_PHOTO"] != nil {
            Task { @MainActor in
                if let ph = ProcessInfo.processInfo.environment["BRICOLO_PHOTO"] {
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
    func reprocessAll() { for i in slots.indices where slots[i].image != nil { process(index: i) } }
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
        let ls = lego
        phase = .working(0.02, L.t("Reconstruction du volume", "Rebuilding the volume")); playing = false
        Task.detached(priority: .userInitiated) {
            do {
                let vox = try Reconstructor.reconstruct(views: views, settings: rs)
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
