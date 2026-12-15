import SwiftUI
import AppKit
import BricoloCore

extension AppModel {
    /// Lit un fichier 3D (OBJ, STL, PLY) et prépare l'aperçu.
    func loadMesh(_ url: URL, texture: URL? = nil) {
        do {
            let mesh = try MeshLoader.load(url: url, textureOverride: texture)
            meshURL = url; meshTextureURL = texture
            meshName = url.deletingPathExtension().lastPathComponent
            meshData = mesh
            meshNeedsTexture = mesh.wantsTexture
            // Les formats CAO (STL) sont le plus souvent « Z en haut » ; OBJ/PLY, « Y en haut ».
            meshOptions.up = url.pathExtension.lowercased() == "stl" ? .z : .y
            // Convention courante (Blender) : le modèle regarde vers −Z en OBJ/PLY, vers −Y en STL ; on le retourne vers la caméra.
            meshOptions.yawQuarter = url.pathExtension.lowercased() == "stl" ? 0 : 2
            meshShowsResult = false
            rebuildMeshPreview()
            phase = .idle
        } catch {
            statusMessage = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        }
    }

    func rebuildMeshPreview() {
        guard let mesh = meshData else { meshScene = nil; return }
        var o = meshOptions
        let c = meshColor.usingColorSpace(.sRGB) ?? meshColor
        o.defaultColor = RGB8(r: UInt8(max(0, min(255, c.redComponent * 255))), g: UInt8(max(0, min(255, c.greenComponent * 255))), b: UInt8(max(0, min(255, c.blueComponent * 255))))
        meshScene = ModelScene(meshPreview: mesh, options: o)
    }

    func generateFromMesh() {
        guard let db, let mesh = meshData else { return }
        var o = meshOptions
        let c = meshColor.usingColorSpace(.sRGB) ?? meshColor
        o.defaultColor = RGB8(r: UInt8(max(0, min(255, c.redComponent * 255))), g: UInt8(max(0, min(255, c.greenComponent * 255))), b: UInt8(max(0, min(255, c.blueComponent * 255))))
        o.colorClusters = lego.paletteSize
        let ls = lego
        let name = meshName ?? L.t("Modèle 3D", "3D model")
        let reference = meshScene?.snapshot(size: CGSize(width: 900, height: 720))
        phase = .working(0.02, L.t("Lecture du modèle", "Reading the model")); playing = false
        Task.detached(priority: .userInitiated) {
            do {
                let vox = try MeshImport.voxelize(mesh, options: o) { p, msg in Task { @MainActor in self.phase = .working(p * 0.55, msg) } }
                if vox.count == 0 { throw ReconstructionError.tooSmall }
                let model = Legolizer.run(model: vox, db: db, settings: ls) { p, msg in
                    Task { @MainActor in self.phase = .working(0.55 + p * 0.45, msg) }
                }
                let steps = Manual.steps(for: model, maxPieces: ls.maxStepPieces)
                let parts = Manual.partsList(for: model, db: db)
                await MainActor.run {
                    self.result = model; self.steps = steps; self.parts = parts
                    self.fidelity = nil
                    self.scene = ModelScene(model: model, steps: steps, db: db)
                    self.loadPhases(vox)
                    self.referenceImage = reference
                    self.currentStep = max(0, steps.count - 1)
                    self.phase = .done; self.tab = .preview; self.meshShowsResult = true
                    if ProcessInfo.processInfo.environment["BRICOLO_NOSAVE"] == nil {
                        let entry = self.library.save(model: model, studs: model.nx, fidelity: nil, thumbnail: self.scene?.snapshot(size: CGSize(width: 460, height: 400)), title: name)
                        self.library.saveVolume(vox, id: entry.id); self.library.saveReference(self.referenceImage, id: entry.id)
                    }
                }
            } catch {
                await MainActor.run { self.phase = .failed((error as? LocalizedError)?.errorDescription ?? L.t("Impossible de convertir ce modèle.", "Could not convert this model.")) }
            }
        }
    }
}
