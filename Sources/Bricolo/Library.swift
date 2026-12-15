import SwiftUI
import AppKit
import BricoloCore

/// Une création sauvegardée : le plan en briques (pièces, dimensions, couleurs utilisées), une miniature et quelques infos.
/// Tout reste sur le Mac, dans Application Support/Bricolo/Bibliotheque.
struct LibraryEntry: Codable, Identifiable, Equatable {
    var id: String
    var title: String
    var date: Date
    var pieceCount: Int
    var studs: Int
    var fidelityShape: Double?
    var fidelityWrong: Double?
    var nx: Int, nz: Int, nl: Int
    var grounded: Bool
    var paletteIDs: [Int]
    var pieces: [[Int]]          // x, z, level, w, d, h, couleur, rotated, rot
    var refs: [String]           // référence de la pièce, parallèle à `pieces`
}

@MainActor
final class Library: ObservableObject {
    @Published private(set) var entries: [LibraryEntry] = []
    let dir: URL

    init() {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first ?? URL(fileURLWithPath: NSTemporaryDirectory())
        dir = base.appendingPathComponent("Bricolo/Bibliotheque", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        reload()
    }

    func reload() {
        let urls = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
        var out = [LibraryEntry]()
        for u in urls where u.pathExtension == "json" {
            if let d = try? Data(contentsOf: u), let e = try? JSONDecoder().decode(LibraryEntry.self, from: d) { out.append(e) }
        }
        entries = out.sorted { $0.date > $1.date }
    }

    func thumbnailURL(_ e: LibraryEntry) -> URL { dir.appendingPathComponent("\(e.id).png") }
    private func jsonURL(_ id: String) -> URL { dir.appendingPathComponent("\(id).json") }

    @discardableResult
    func save(model: LegoModel, studs: Int, fidelity: (shape: Double, wrong: Double)?, thumbnail: NSImage?, title: String? = nil) -> LibraryEntry {
        let f = DateFormatter(); f.dateStyle = .medium; f.timeStyle = .short
        let e = LibraryEntry(id: UUID().uuidString, title: ProcessInfo.processInfo.environment["BRICOLO_TITLE"] ?? title ?? (L.t("Création du ", "Creation of ") + f.string(from: Date())), date: Date(), pieceCount: model.pieces.count,
                             studs: studs, fidelityShape: fidelity?.shape, fidelityWrong: fidelity?.wrong, nx: model.nx, nz: model.nz, nl: model.nl,
                             grounded: model.grounded, paletteIDs: model.palette.map { $0.id },
                             pieces: model.pieces.map { [$0.x, $0.z, $0.level, $0.w, $0.d, $0.h, $0.colorID, $0.rotated ? 1 : 0, $0.rot] },
                             refs: model.pieces.map { $0.ref })
        if let d = try? JSONEncoder().encode(e) { try? d.write(to: jsonURL(e.id), options: .atomic) }
        if let t = thumbnail, let tiff = t.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff), let png = rep.representation(using: .png, properties: [:]) {
            try? png.write(to: thumbnailURL(e), options: .atomic)
        }
        reload()
        return e
    }

    func rename(_ e: LibraryEntry, to title: String) {
        var n = e; n.title = title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? e.title : title
        if let d = try? JSONEncoder().encode(n) { try? d.write(to: jsonURL(e.id), options: .atomic) }
        reload()
    }

    func delete(_ e: LibraryEntry) {
        try? FileManager.default.removeItem(at: jsonURL(e.id))
        try? FileManager.default.removeItem(at: thumbnailURL(e))
        try? FileManager.default.removeItem(at: volumeURL(e.id))
        try? FileManager.default.removeItem(at: referenceURL(e.id))
        reload()
    }

    /// Reconstruit le plan sauvegardé ; nil si la base de pièces ne connaît plus une couleur.
    private func volumeURL(_ id: String) -> URL { jsonURL(id).deletingPathExtension().appendingPathExtension("vol") }

    /// Volume intermédiaire (peau détectée + cases pleines colorées), compressé : permet de rouvrir l'onglet « Volume » d'une création.
    func saveVolume(_ v: VoxelModel, id: String) {
        var d = Data()
        func put<T>(_ x: T) { var y = x; withUnsafeBytes(of: &y) { d.append(contentsOf: $0) } }
        put(Int32(v.nx)); put(Int32(v.nz)); put(Int32(v.nl)); put(v.shellBlockMM); put(Int32(v.shell.count))
        v.shell.withUnsafeBufferPointer { d.append(Data(buffer: $0)) }
        var bits = [UInt8](repeating: 0, count: (v.filled.count + 7) / 8)
        var cols = [UInt8](); cols.reserveCapacity(v.filled.count * 3 / 2)
        for i in 0..<v.filled.count where v.filled[i] { bits[i >> 3] |= 1 << UInt8(i & 7); cols.append(v.rgb[i].r); cols.append(v.rgb[i].g); cols.append(v.rgb[i].b) }
        var photo = [UInt8](); photo.reserveCapacity(cols.count)
        let hasPhoto = v.rgbPhoto.count == v.rgb.count
        for i in 0..<v.filled.count where v.filled[i] { let c = hasPhoto ? v.rgbPhoto[i] : v.rgb[i]; photo.append(c.r); photo.append(c.g); photo.append(c.b) }
        var rawBits = [UInt8](repeating: 0, count: (v.filled.count + 7) / 8)
        if v.rawFilled.count == v.filled.count { for i in 0..<v.filled.count where v.rawFilled[i] { rawBits[i >> 3] |= 1 << UInt8(i & 7) } }
        d.append(contentsOf: bits); d.append(contentsOf: cols); d.append(contentsOf: photo); d.append(contentsOf: rawBits)
        if let z = try? (d as NSData).compressed(using: .zlib) { try? (z as Data).write(to: volumeURL(id), options: .atomic) }
    }

    private func referenceURL(_ id: String) -> URL { jsonURL(id).deletingPathExtension().appendingPathExtension("ref.png") }
    func saveReference(_ img: NSImage?, id: String) {
        guard let img, let tiff = img.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff), let png = rep.representation(using: .png, properties: [:]) else { return }
        try? png.write(to: referenceURL(id), options: .atomic)
    }
    func reference(for e: LibraryEntry) -> NSImage? { NSImage(contentsOf: referenceURL(e.id)) }

    func volume(for e: LibraryEntry) -> VoxelModel? {
        guard let z = try? Data(contentsOf: volumeURL(e.id)), let raw = try? (z as NSData).decompressed(using: .zlib) as Data else { return nil }
        var o = 0
        func get<T>(_ t: T.Type) -> T { let v: T = raw.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: o, as: T.self) }; o += MemoryLayout<T>.size; return v }
        let nx = Int(get(Int32.self)), nz = Int(get(Int32.self)), nl = Int(get(Int32.self)); let block = get(Float.self); let ns = Int(get(Int32.self))
        guard nx > 0, nz > 0, nl > 0, raw.count >= o + ns * 4 else { return nil }
        var v = VoxelModel(nx: nx, nz: nz, nl: nl)
        v.shellBlockMM = block
        v.shell = raw.withUnsafeBytes { Array($0.bindMemory(to: Float.self)[(o / 4)..<(o / 4 + ns)]) }
        o += ns * 4
        let n = nx * nz * nl, nb = (n + 7) / 8
        guard raw.count >= o + nb else { return nil }
        var c = o + nb
        var order = [Int]()
        for i in 0..<n where raw[o + (i >> 3)] & (1 << UInt8(i & 7)) != 0 {
            guard c + 2 < raw.count else { break }
            v.filled[i] = true; v.rgb[i] = RGB8(r: raw[c], g: raw[c + 1], b: raw[c + 2]); c += 3; order.append(i)
        }
        if raw.count >= c + order.count * 3 {
            v.rgbPhoto = v.rgb
            for i in order { v.rgbPhoto[i] = RGB8(r: raw[c], g: raw[c + 1], b: raw[c + 2]); c += 3 }
        }
        if raw.count >= c + nb {
            var rf = [Bool](repeating: false, count: n)
            for i in 0..<n where raw[c + (i >> 3)] & (1 << UInt8(i & 7)) != 0 { rf[i] = true }
            v.rawFilled = rf
        }
        return v
    }

    func model(for e: LibraryEntry, db: PartsDatabase) -> LegoModel? {
        let pal = e.paletteIDs.compactMap { db.colors[$0] }
        var ps = [PlacedPiece]()
        for (i, r) in e.pieces.enumerated() where r.count >= 9 && i < e.refs.count {
            ps.append(PlacedPiece(id: i, ref: e.refs[i], colorID: r[6], x: r[0], z: r[1], level: r[2], w: r[3], d: r[4], h: r[5], rotated: r[7] == 1, rot: r[8]))
        }
        guard !ps.isEmpty else { return nil }
        var rep = SolidityReport(); rep.pieceCount = ps.count
        return LegoModel(nx: e.nx, nz: e.nz, nl: e.nl, pieces: ps, report: rep, palette: pal, grounded: e.grounded)
    }
}

struct LibraryView: View {
    @EnvironmentObject var m: AppModel
    @State private var renaming: LibraryEntry?
    @State private var deleting: LibraryEntry?
    @State private var newTitle = ""
    @State private var search = ""
    let cols = [GridItem(.adaptive(minimum: 200, maximum: 280), spacing: 16)]

    var shown: [LibraryEntry] {
        let q = search.trimmingCharacters(in: .whitespaces).lowercased()
        return q.isEmpty ? m.library.entries : m.library.entries.filter { $0.title.lowercased().contains(q) }
    }

    var body: some View {
        VStack(spacing: 0) {
            SectionHeader(section: .library, title: L.t("Bibliothèque", "Library"),
                          subtitle: L.t("\(m.library.entries.count) création(s) enregistrée(s) sur ce Mac", "\(m.library.entries.count) creation(s) saved on this Mac")) {
                if m.library.entries.count > 3 {
                    HStack(spacing: 6) { Image(systemName: "magnifyingglass").foregroundStyle(Theme.purple); TextField(L.t("Rechercher", "Search"), text: $search).textFieldStyle(.plain) }
                        .padding(.horizontal, 12).padding(.vertical, 7).frame(width: 200)
                        .background(Capsule().fill(Color(nsColor: .controlBackgroundColor).opacity(0.9)))
                        .overlay(Capsule().strokeBorder(Theme.purple.opacity(0.2)))
                }
                Button { m.showLibrary = false } label: { Label(L.t("Nouvelle création", "New creation"), systemImage: "plus") }
                    .buttonStyle(PrimaryButtonStyle(tint: Theme.purple)).fixedSize()
            }
            if m.library.entries.isEmpty {
                VStack(spacing: 12) {
                    IconBadge(symbol: "square.stack.3d.up.fill", tint: Theme.purple, size: 76)
                    Text(L.t("Aucune création pour l'instant", "Nothing here yet")).font(.system(size: 22, weight: .bold, design: .rounded))
                    Text(L.t("Chaque plan que vous générez est enregistré ici, sur ce Mac, et peut être rouvert sans refaire le calcul.", "Every plan you generate is saved here, on this Mac, and can be reopened without recomputing."))
                        .font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: 380)
                    Button(L.t("Créer un plan", "Create a plan")) { m.showLibrary = false }.buttonStyle(PrimaryButtonStyle()).padding(.top, 6)
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView { LazyVGrid(columns: cols, spacing: 16) { ForEach(shown) { e in LibraryCard(e: e, onRename: { newTitle = e.title; renaming = e }, onDelete: { deleting = e }) } }.padding(20) }
            }
        }
        .sheet(item: $renaming) { e in
            VStack(alignment: .leading, spacing: 12) {
                Text(L.t("Renommer", "Rename")).font(.headline)
                TextField("", text: $newTitle).textFieldStyle(.roundedBorder).frame(width: 320)
                HStack { Spacer(); Button(L.t("Annuler", "Cancel")) { renaming = nil }; Button("OK") { m.library.rename(e, to: newTitle); renaming = nil }.keyboardShortcut(.defaultAction) }
            }.padding(20)
        }
        .confirmationDialog(L.t("Supprimer cette création ?", "Delete this creation?"), isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), titleVisibility: .visible) {
            Button(L.t("Supprimer", "Delete"), role: .destructive) { if let d = deleting { m.library.delete(d) }; deleting = nil }
            Button(L.t("Annuler", "Cancel"), role: .cancel) { deleting = nil }
        } message: { Text(L.t("Elle sera définitivement effacée de ce Mac.", "It will be permanently removed from this Mac.")) }
    }
}

struct LibraryCard: View {
    @EnvironmentObject var m: AppModel
    let e: LibraryEntry
    var onRename: () -> Void
    var onDelete: () -> Void
    @State private var hover = false

    var fidelityTint: Color? {
        guard let s = e.fidelityShape else { return nil }
        let w = e.fidelityWrong ?? 0
        return (s < 0.75 || w > 40) ? Theme.bad : (s >= 0.88 && w < 25) ? Theme.good : Theme.warn
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ZStack(alignment: .topTrailing) {
                Rectangle().fill(LinearGradient(colors: [Theme.purple.opacity(0.14), Theme.blue.opacity(0.08)], startPoint: .topLeading, endPoint: .bottomTrailing))
                if let img = NSImage(contentsOf: m.library.thumbnailURL(e)) { Image(nsImage: img).resizable().scaledToFit().padding(10) }
                else { Image(systemName: "cube").font(.largeTitle).foregroundStyle(.secondary) }
                if hover {
                    HStack(spacing: 4) {
                        iconButton("pencil", L.t("Renommer", "Rename"), onRename)
                        iconButton("trash", L.t("Supprimer", "Delete"), onDelete)
                    }.padding(8).transition(.opacity)
                }
            }.aspectRatio(1.2, contentMode: .fit).clipped()
            VStack(alignment: .leading, spacing: 5) {
                Text(e.title).font(.system(size: 14, weight: .semibold, design: .rounded)).lineLimit(1)
                HStack(spacing: 6) {
                    Text("\(e.pieceCount) " + L.t("pièces", "pieces")).font(.system(size: 11, weight: .semibold)).padding(.horizontal, 7).padding(.vertical, 2).background(Capsule().fill(Theme.accent.opacity(0.14))).foregroundStyle(Theme.accent)
                    Text("\(e.studs) " + L.t("tenons", "studs")).font(.system(size: 11, weight: .semibold)).padding(.horizontal, 7).padding(.vertical, 2).background(Capsule().fill(Theme.blue.opacity(0.14))).foregroundStyle(Theme.blue)
                    Spacer()
                    if let t = fidelityTint, let s = e.fidelityShape { Circle().fill(t).frame(width: 8, height: 8).help(L.t("Fidélité aux photos : \(Int(s * 100)) %", "Fidelity to the photos: \(Int(s * 100)) %")) }
                }
                Text(e.date.formatted(date: .abbreviated, time: .shortened)).font(.caption2).foregroundStyle(.tertiary)
            }.padding(12)
        }
        .clipShape(RoundedRectangle(cornerRadius: Theme.radius, style: .continuous))
        .cardBackground(highlighted: hover, tint: Theme.purple)
        .scaleEffect(hover ? 1.025 : 1)
        .contentShape(RoundedRectangle(cornerRadius: Theme.radius))
        .onHover { h in withAnimation(.easeInOut(duration: 0.12)) { hover = h } }
        .onTapGesture { m.openFromLibrary(e) }
        .contextMenu {
            Button(L.t("Ouvrir", "Open")) { m.openFromLibrary(e) }
            Button(L.t("Renommer…", "Rename…"), action: onRename)
            Divider()
            Button(L.t("Supprimer", "Delete"), role: .destructive, action: onDelete)
        }
    }

    func iconButton(_ sym: String, _ help: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: sym).font(.caption.weight(.semibold)).frame(width: 24, height: 24).background(Circle().fill(.regularMaterial)) }
            .buttonStyle(.plain).help(help)
    }
}
