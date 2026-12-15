import SwiftUI
import AppKit
import BricoloCore

// MARK: - Données : index des sets LEGO (Rebrickable) + notices officielles (lego.com), téléchargées à la demande

struct LegoSet: Identifiable, Hashable {
    let id: String          // « 10294-1 »
    let name: String
    let year: Int
    let themeId: Int
    let parts: Int
    let img: String
    /// Numéro commercial utilisé par lego.com (« 10294 »).
    var base: String { String(id.split(separator: "-").first ?? Substring(id)) }
}

struct NoticeDoc: Identifiable, Hashable {
    let url: URL
    let label: String
    var id: URL { url }
    var fileName: String { url.lastPathComponent }
}

enum NoticeSort: String, CaseIterable, Identifiable {
    case newest, oldest, name, parts
    var id: String { rawValue }
    var label: String {
        switch self {
        case .newest: return L.t("Plus récents", "Newest")
        case .oldest: return L.t("Plus anciens", "Oldest")
        case .name: return L.t("Nom", "Name")
        case .parts: return L.t("Nombre de pièces", "Piece count")
        }
    }
}

@MainActor
final class NoticesStore: ObservableObject {
    @Published private(set) var sets: [LegoSet] = []
    @Published private(set) var themes: [Int: (name: String, parent: Int?)] = [:]
    @Published private(set) var fresh: Set<String> = []
    @Published private(set) var lastUpdate: Date?
    @Published private(set) var updating = false
    @Published var message: String?

    private var rootOf: [Int: Int] = [:]
    private let dir: URL
    private static let ua = "Mozilla/5.0 (Macintosh; Intel Mac OS X 14_0) AppleWebKit/605.1.15 Bricolo/1.0"
    private static let updateKey = "notices.lastUpdate"

    init() {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Bricolo/Notices", isDirectory: true)
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        dir = base
        if let t = UserDefaults.standard.object(forKey: Self.updateKey) as? Date { lastUpdate = t }
        if let d = try? Data(contentsOf: base.appendingPathComponent("fresh.json")),
           let a = try? JSONDecoder().decode([String].self, from: d) { fresh = Set(a) }
        reload()
    }

    // MARK: Index

    private func reload() {
        if let d = try? Data(contentsOf: dir.appendingPathComponent("themes.csv")) {
            var t: [Int: (name: String, parent: Int?)] = [:]
            for r in Self.parseCSV(d).dropFirst() where r.count >= 3 {
                if let id = Int(r[0]) { t[id] = (r[1], Int(r[2])) }
            }
            themes = t
            var roots: [Int: Int] = [:]
            for id in t.keys {
                var cur = id, guardN = 0
                while let p = t[cur]?.parent, guardN < 12 { cur = p; guardN += 1 }
                roots[id] = cur
            }
            rootOf = roots
        }
        if let d = try? Data(contentsOf: dir.appendingPathComponent("sets.csv")) {
            var out: [LegoSet] = []
            out.reserveCapacity(30000)
            for r in Self.parseCSV(d).dropFirst() where r.count >= 6 {
                // Sans pièces ni numéro commercial, ce n'est pas un set avec notice (fiches de base de données, livres, annonces).
                guard (Int(r[4]) ?? 0) > 0, r[0].first?.isNumber == true else { continue }
                out.append(LegoSet(id: r[0], name: r[1], year: Int(r[2]) ?? 0, themeId: Int(r[3]) ?? 0, parts: Int(r[4]) ?? 0, img: r[5]))
            }
            sets = out
        }
    }

    var hasIndex: Bool { !sets.isEmpty }
    func rootTheme(_ id: Int) -> Int { rootOf[id] ?? id }
    func themeName(_ id: Int) -> String { themes[id]?.name ?? "—" }
    func themePath(_ id: Int) -> String {
        var names: [String] = [], cur: Int? = id, n = 0
        while let c = cur, let t = themes[c], n < 8 { names.insert(t.name, at: 0); cur = t.parent; n += 1 }
        return names.isEmpty ? "—" : names.joined(separator: " › ")
    }
    var rootThemes: [(id: Int, name: String)] {
        let used = Set(sets.map { rootTheme($0.themeId) })
        return used.compactMap { id in themes[id].map { (id, $0.name) } }.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }
    var years: [Int] { Array(Set(sets.map(\.year).filter { $0 > 0 })).sorted(by: >) }
    var isStale: Bool { lastUpdate.map { Date().timeIntervalSince($0) > 7 * 86400 } ?? true }

    /// Met à jour l'index à partir des fichiers publics de Rebrickable. En cas d'échec (hors ligne), l'index déjà présent reste utilisable.
    func refresh() async {
        guard !updating else { return }
        updating = true; message = nil
        defer { updating = false }
        do {
            let s = try await Self.fetchCSV("sets")
            let t = try await Self.fetchCSV("themes")
            let before = Set(sets.map(\.id))
            try s.write(to: dir.appendingPathComponent("sets.csv"), options: .atomic)
            try t.write(to: dir.appendingPathComponent("themes.csv"), options: .atomic)
            reload()
            if !before.isEmpty {
                let added = Set(sets.map(\.id)).subtracting(before)
                if !added.isEmpty { fresh = added; saveFresh() }
            }
            lastUpdate = Date()
            UserDefaults.standard.set(lastUpdate, forKey: Self.updateKey)
        } catch {
            message = hasIndex
                ? L.t("Mise à jour impossible (hors ligne ?). L'index déjà enregistré reste disponible.", "Update failed (offline?). The saved index is still available.")
                : L.t("Impossible de récupérer l'index. Vérifie ta connexion internet.", "Could not fetch the index. Check your internet connection.")
        }
    }

    func clearFresh() { fresh = []; saveFresh() }
    private func saveFresh() {
        if let d = try? JSONEncoder().encode(Array(fresh)) { try? d.write(to: dir.appendingPathComponent("fresh.json"), options: .atomic) }
    }

    private static func fetchCSV(_ name: String) async throws -> Data {
        var req = URLRequest(url: URL(string: "https://cdn.rebrickable.com/media/downloads/\(name).csv.gz")!)
        req.setValue(ua, forHTTPHeaderField: "User-Agent"); req.timeoutInterval = 60
        let (data, resp) = try await URLSession.shared.data(for: req)
        guard (resp as? HTTPURLResponse)?.statusCode == 200, !data.isEmpty else { throw URLError(.badServerResponse) }
        return try await Task.detached { try gunzip(data) }.value
    }

    nonisolated static func gunzip(_ data: Data) throws -> Data {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("bricolo-\(UUID().uuidString).gz")
        try data.write(to: tmp); defer { try? FileManager.default.removeItem(at: tmp) }
        let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/bin/gunzip"); p.arguments = ["-c", tmp.path]
        let pipe = Pipe(); p.standardOutput = pipe; p.standardError = FileHandle.nullDevice
        try p.run()
        let out = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        guard p.terminationStatus == 0, !out.isEmpty else { throw URLError(.cannotDecodeContentData) }
        return out
    }

    /// CSV minimal avec guillemets (les noms de sets contiennent des virgules).
    nonisolated static func parseCSV(_ data: Data) -> [[String]] {
        var rows: [[String]] = [], row: [String] = [], field: [UInt8] = []
        var quoted = false
        func endField() { row.append(String(decoding: field, as: UTF8.self)); field.removeAll(keepingCapacity: true) }
        let b = [UInt8](data); var i = 0
        while i < b.count {
            let c = b[i]
            if quoted {
                if c == 34 { if i + 1 < b.count, b[i + 1] == 34 { field.append(34); i += 1 } else { quoted = false } }
                else { field.append(c) }
            } else if c == 34 { quoted = true }
            else if c == 44 { endField() }
            else if c == 10 { endField(); rows.append(row); row = [] }
            else if c != 13 { field.append(c) }
            i += 1
        }
        if !field.isEmpty || !row.isEmpty { endField(); rows.append(row) }
        return rows
    }

    // MARK: Notices officielles (lego.com)

    func officialPage(_ s: LegoSet) -> URL { URL(string: "https://www.lego.com/fr-fr/service/building-instructions/\(s.base)")! }

    /// Liste les PDF officiels publiés pour ce set. Peut être vide : LEGO n'a pas numérisé tous les anciens sets.
    func documents(for s: LegoSet) async throws -> [NoticeDoc] {
        var req = URLRequest(url: officialPage(s)); req.setValue(Self.ua, forHTTPHeaderField: "User-Agent"); req.timeoutInterval = 30
        let (data, resp) = try await URLSession.shared.data(for: req)
        guard (resp as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
        let html = String(decoding: data, as: UTF8.self)
        // Nouveau stockage (assets.prod.dbix.i.lego.com/pdf/<set>/…) et ancien (product-assets/product.bi.*) : on accepte les deux.
        let re = try NSRegularExpression(pattern: #"https://(?:assets\.prod\.dbix\.i\.lego\.com/pdf/\#(s.base)/|www\.lego\.com/cdn/product-assets/product\.bi\.[a-z.]*pdf/)[^"'<>\\]+?\.pdf"#)
        var seen = Set<String>(), docs: [NoticeDoc] = []
        for m in re.matches(in: html, range: NSRange(html.startIndex..., in: html)) {
            guard let r = Range(m.range, in: html) else { continue }
            let raw = String(html[r]).replacingOccurrences(of: " ", with: "%20")
            guard let url = URL(string: raw), seen.insert(url.lastPathComponent).inserted else { continue }
            docs.append(NoticeDoc(url: url, label: Self.label(for: url)))
        }
        // Plusieurs PDF « principaux » (un par livret) portent le même nom : on les numérote dans l'ordre de leur identifiant.
        let core = docs.filter { Self.isCore($0.url) }.sorted { $0.fileName < $1.fileName }
        var out = docs.map { d -> NoticeDoc in
            if core.count > 1, let i = core.firstIndex(of: d) { return NoticeDoc(url: d.url, label: L.t("Notice principale ", "Main instructions ") + String(i + 1)) }
            if d.url.absoluteString.contains("product.bi.additional"), d.label.hasPrefix(L.t("Livret ", "Booklet ")) { return NoticeDoc(url: d.url, label: d.label + L.t(" (autre version)", " (other version)")) }
            return d
        }
        out.sort { $0.label.localizedStandardCompare($1.label) == .orderedAscending }
        return out
    }

    /// Notice principale : ancien dossier « product.bi.core.pdf », ou nouveau PDF nommé par son seul numéro (ex. 6555205.pdf).
    nonisolated static func isCore(_ url: URL) -> Bool {
        if url.absoluteString.contains("product.bi.core.pdf") { return true }
        return url.deletingPathExtension().lastPathComponent.allSatisfy(\.isNumber)
    }

    nonisolated static func label(for url: URL) -> String {
        let n = url.lastPathComponent.removingPercentEncoding ?? url.lastPathComponent
        if isCore(url) { return L.t("Notice principale", "Main instructions") }
        if let r = n.range(of: #"BK(\d+)"#, options: .regularExpression) {
            return L.t("Livret ", "Booklet ") + n[r].dropFirst(2)
        }
        return n.replacingOccurrences(of: ".pdf", with: "").replacingOccurrences(of: "_", with: " ")
    }

    func cachedURL(_ s: LegoSet, _ d: NoticeDoc) -> URL {
        dir.appendingPathComponent("pdf/\(s.base)/\(d.fileName.removingPercentEncoding ?? d.fileName)")
    }
    func isCached(_ s: LegoSet, _ d: NoticeDoc) -> Bool { FileManager.default.fileExists(atPath: cachedURL(s, d).path) }

    /// Télécharge le PDF dans le cache local (une seule fois) et renvoie son emplacement.
    func download(_ s: LegoSet, _ d: NoticeDoc) async throws -> URL {
        let dest = cachedURL(s, d)
        if FileManager.default.fileExists(atPath: dest.path) { return dest }
        try FileManager.default.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
        var req = URLRequest(url: d.url); req.setValue(Self.ua, forHTTPHeaderField: "User-Agent"); req.timeoutInterval = 600
        let (tmp, resp) = try await URLSession.shared.download(for: req)
        guard (resp as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
        try? FileManager.default.removeItem(at: dest)
        try FileManager.default.moveItem(at: tmp, to: dest)
        return dest
    }

    var cacheFolder: URL { dir.appendingPathComponent("pdf") }
    var cacheBytes: Int64 {
        guard let en = FileManager.default.enumerator(at: cacheFolder, includingPropertiesForKeys: [.fileSizeKey]) else { return 0 }
        var t: Int64 = 0
        for case let u as URL in en { t += Int64((try? u.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
        return t
    }
}

// MARK: - Onglet « Notices »

struct NoticesView: View {
    @StateObject private var store = NoticesStore()
    @State private var search = ""
    @State private var theme: Int? = nil
    @State private var year: Int? = nil
    @State private var sort: NoticeSort = .newest
    @State private var onlyFresh = false
    @State private var limit = 240
    @State private var selected: LegoSet?
    let cols = [GridItem(.adaptive(minimum: 170, maximum: 230), spacing: 14)]

    var filtered: [LegoSet] {
        var a = store.sets
        let q = search.trimmingCharacters(in: .whitespaces).lowercased()
        if !q.isEmpty { a = a.filter { $0.name.lowercased().contains(q) || $0.id.hasPrefix(q) || $0.base == q } }
        if let t = theme { a = a.filter { store.rootTheme($0.themeId) == t } }
        if let y = year { a = a.filter { $0.year == y } }
        if onlyFresh { a = a.filter { store.fresh.contains($0.id) } }
        switch sort {
        case .newest: a.sort { ($0.year, $1.name) > ($1.year, $0.name) }
        case .oldest: a.sort { ($0.year, $0.name) < ($1.year, $1.name) }
        case .name: a.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        case .parts: a.sort { $0.parts > $1.parts }
        }
        return a
    }

    var body: some View {
        let list = filtered
        VStack(spacing: 0) {
            header(count: list.count)
            Divider()
            if !store.hasIndex {
                empty
            } else if list.isEmpty {
                VStack(spacing: 8) { Image(systemName: "magnifyingglass").font(.largeTitle).foregroundStyle(.secondary); Text(L.t("Aucun set ne correspond.", "No matching set.")).foregroundStyle(.secondary) }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVGrid(columns: cols, spacing: 14) {
                        ForEach(list.prefix(limit)) { s in
                            SetCard(set: s, isNew: store.fresh.contains(s.id), theme: store.themeName(s.themeId)).onTapGesture { selected = s }
                        }
                    }.padding(20)
                    if list.count > limit {
                        Button(L.t("Afficher plus (\(list.count - limit) restants)", "Show more (\(list.count - limit) left)")) { limit += 240 }
                            .padding(.bottom, 24)
                    }
                    footer
                }
            }
        }
        .sheet(item: $selected) { s in SetDetail(store: store, set: s) { selected = nil } }
        .onChange(of: search) { _ in limit = 240 }
        .onChange(of: theme) { _ in limit = 240 }
        .onChange(of: year) { _ in limit = 240 }
        .onChange(of: sort) { _ in limit = 240 }
        .onChange(of: onlyFresh) { _ in limit = 240 }
        .task { if store.isStale { await store.refresh() } }
    }

    func header(count: Int) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            SectionHeader(section: .notices, title: L.t("Notices LEGO officielles", "Official LEGO instructions"), subtitle: subtitle(count)) {
                if !store.fresh.isEmpty {
                    Toggle(isOn: $onlyFresh) { Label(L.t("Nouveautés (\(store.fresh.count))", "New (\(store.fresh.count))"), systemImage: "sparkles") }.toggleStyle(.button).tint(AppSection.notices.color)
                }
                Button { Task { await store.refresh() } } label: {
                    if store.updating { ProgressView().controlSize(.small) } else { Label(L.t("Mettre à jour", "Update"), systemImage: "arrow.triangle.2.circlepath") }
                }.buttonStyle(PrimaryButtonStyle(tint: AppSection.notices.color)).fixedSize().disabled(store.updating)
            }
            HStack(spacing: 10) {
                HStack(spacing: 6) { Image(systemName: "magnifyingglass").foregroundStyle(.secondary); TextField(L.t("Nom ou numéro (ex. 10294)", "Name or number (e.g. 10294)"), text: $search).textFieldStyle(.plain) }
                    .padding(.horizontal, 12).padding(.vertical, 7).frame(maxWidth: 300)
                    .background(Capsule().fill(Color(nsColor: .controlBackgroundColor).opacity(0.9)))
                    .overlay(Capsule().strokeBorder(AppSection.notices.color.opacity(0.25)))
                Picker("", selection: $theme) {
                    Text(L.t("Tous les thèmes", "All themes")).tag(Int?.none)
                    ForEach(store.rootThemes, id: \.id) { Text($0.name).tag(Int?.some($0.id)) }
                }.labelsHidden().frame(width: 190)
                Picker("", selection: $year) {
                    Text(L.t("Toutes les années", "All years")).tag(Int?.none)
                    ForEach(store.years, id: \.self) { Text(String($0)).tag(Int?.some($0)) }
                }.labelsHidden().frame(width: 150)
                Picker("", selection: $sort) { ForEach(NoticeSort.allCases) { Text($0.label).tag($0) } }.labelsHidden().frame(width: 170)
                Spacer()
            }
            if let msg = store.message { Label(msg, systemImage: "wifi.slash").font(.caption).foregroundStyle(Theme.warn).padding(.top, 8) }
        }.padding(.horizontal, 22).padding(.bottom, 12)
    }

    func subtitle(_ count: Int) -> String {
        guard store.hasIndex else { return L.t("Index non encore téléchargé", "Index not downloaded yet") }
        var s = L.t("\(count) set(s)", "\(count) set(s)")
        if let d = store.lastUpdate { s += " · " + L.t("index mis à jour le ", "index updated ") + d.formatted(date: .abbreviated, time: .omitted) }
        return s
    }

    var empty: some View {
        VStack(spacing: 12) {
            if store.updating { ProgressView(); Text(L.t("Téléchargement de l'index des sets…", "Downloading the set index…")).foregroundStyle(.secondary) }
            else {
                IconBadge(symbol: "books.vertical.fill", tint: AppSection.notices.color, size: 76)
                Text(L.t("L'index des sets n'est pas encore sur ce Mac.", "The set index is not on this Mac yet.")).font(.headline)
                Text(L.t("Cet onglet a besoin d'internet une première fois ; ensuite l'index reste consultable hors ligne.", "This tab needs internet once; afterwards the index works offline.")).font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
                Button(L.t("Télécharger l'index", "Download the index")) { Task { await store.refresh() } }.buttonStyle(PrimaryButtonStyle(tint: AppSection.notices.color))
            }
        }.padding(40).frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    var footer: some View {
        VStack(spacing: 4) {
            Text(L.t("Index des sets : Rebrickable. Notices : fichiers officiels de lego.com, téléchargés à la demande sur ton Mac.", "Set index: Rebrickable. Instructions: official lego.com files, downloaded on demand to your Mac."))
            Text(L.t("LEGO® est une marque de The LEGO Group, qui n'est pas affilié à Bricolo.", "LEGO® is a trademark of The LEGO Group, which is not affiliated with Bricolo."))
            let b = store.cacheBytes
            if b > 0 { Button(L.t("Notices téléchargées : \(ByteCountFormatter.string(fromByteCount: b, countStyle: .file)) — afficher le dossier", "Downloaded instructions: \(ByteCountFormatter.string(fromByteCount: b, countStyle: .file)) — show folder")) { NSWorkspace.shared.open(store.cacheFolder) }.buttonStyle(.link) }
        }.font(.caption2).foregroundStyle(.secondary).multilineTextAlignment(.center).padding(.horizontal, 20).padding(.bottom, 20)
    }
}

struct SetCard: View {
    @State private var hover = false
    let set: LegoSet
    let isNew: Bool
    let theme: String
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ZStack(alignment: .topLeading) {
                LinearGradient(colors: [Color.white, AppSection.notices.color.opacity(0.14)], startPoint: .top, endPoint: .bottom)
                AsyncImage(url: URL(string: set.img)) { p in
                    switch p {
                    case .success(let i): i.resizable().scaledToFit().padding(6)
                    case .failure: Image(systemName: "shippingbox").font(.largeTitle).foregroundStyle(.secondary)
                    default: ProgressView().controlSize(.small)
                    }
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
                if isNew { Text(L.t("NOUVEAU", "NEW")).font(.system(size: 9, weight: .heavy, design: .rounded)).foregroundStyle(.white).padding(.horizontal, 7).padding(.vertical, 3).background(Capsule().fill(Theme.accentGradient)).shadow(color: Theme.accent.opacity(0.4), radius: 3, y: 1).padding(7) }
            }.frame(height: 120).clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            Text(set.name).font(.system(size: 14, weight: .semibold, design: .rounded)).lineLimit(2).frame(height: 36, alignment: .topLeading)
            Text("\(set.base) · \(set.year > 0 ? String(set.year) : "—") · \(set.parts) \(L.t("pièces", "pcs"))").font(.caption).foregroundStyle(.secondary).lineLimit(1)
            Text(theme).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
        }
        .padding(10).cardBackground(highlighted: hover, tint: AppSection.notices.color).scaleEffect(hover ? 1.03 : 1).contentShape(Rectangle())
        .onHover { h in withAnimation(.easeOut(duration: 0.12)) { hover = h } }
    }
}

struct SetDetail: View {
    @ObservedObject var store: NoticesStore
    let set: LegoSet
    var close: () -> Void
    @State private var docs: [NoticeDoc]?
    @State private var loadError: String?
    @State private var busy: Set<URL> = []
    @State private var failure: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 16) {
                AsyncImage(url: URL(string: set.img)) { p in
                    if let i = p.image { i.resizable().scaledToFit() } else { ProgressView().controlSize(.small) }
                }.frame(width: 150, height: 120).background(Color.white).clipShape(RoundedRectangle(cornerRadius: 8))
                VStack(alignment: .leading, spacing: 4) {
                    Text(set.name).font(.title3.bold())
                    Text("\(set.base) · \(set.year > 0 ? String(set.year) : "—") · \(set.parts) \(L.t("pièces", "pieces"))").foregroundStyle(.secondary)
                    Text(store.themePath(set.themeId)).font(.caption).foregroundStyle(.secondary)
                    HStack {
                        Link(L.t("Page officielle LEGO", "Official LEGO page"), destination: store.officialPage(set))
                        Link("Rebrickable", destination: URL(string: "https://rebrickable.com/sets/\(set.id)/")!)
                    }.font(.caption).padding(.top, 4)
                }
                Spacer()
                Button(L.t("Fermer", "Close"), action: close).keyboardShortcut(.cancelAction)
            }
            Divider()
            Text(L.t("Notices de montage", "Building instructions")).font(.headline)
            if let docs {
                if docs.isEmpty {
                    Text(L.t("Aucune notice numérisée trouvée chez LEGO pour ce set. C'est fréquent pour les sets anciens.", "No digitised instructions found at LEGO for this set. Common for older sets.")).font(.callout).foregroundStyle(.secondary)
                } else {
                    ScrollView { VStack(spacing: 8) { ForEach(docs) { d in
                        HStack {
                            Image(systemName: "doc.richtext").foregroundStyle(Theme.accent)
                            Text(d.label)
                            Spacer()
                            if busy.contains(d.id) { ProgressView().controlSize(.small); Text(L.t("Téléchargement…", "Downloading…")).font(.caption).foregroundStyle(.secondary) }
                            else if store.isCached(set, d) { Button(L.t("Ouvrir", "Open")) { open(d) }.buttonStyle(PrimaryButtonStyle()) }
                            else { Button(L.t("Télécharger et ouvrir", "Download & open")) { open(d) } }
                        }.padding(10).cardBackground()
                    } }.padding(.vertical, 2) }
                }
            } else if let loadError {
                Label(loadError, systemImage: "wifi.slash").font(.callout).foregroundStyle(Theme.warn)
                Button(L.t("Réessayer", "Retry")) { Task { await load() } }
            } else {
                HStack { ProgressView().controlSize(.small); Text(L.t("Recherche des notices chez LEGO…", "Looking up instructions at LEGO…")).foregroundStyle(.secondary) }
            }
            if let failure { Label(failure, systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(Theme.bad) }
            Spacer(minLength: 0)
        }
        .padding(22).frame(width: 600, height: 460)
        .task { await load() }
    }

    func load() async {
        loadError = nil
        do { docs = try await store.documents(for: set) }
        catch { loadError = L.t("Impossible de joindre lego.com. Vérifie ta connexion.", "Could not reach lego.com. Check your connection.") }
    }

    func open(_ d: NoticeDoc) {
        failure = nil; busy.insert(d.id)
        Task {
            do { NSWorkspace.shared.open(try await store.download(set, d)) }
            catch { failure = L.t("Téléchargement impossible : ", "Download failed: ") + error.localizedDescription }
            busy.remove(d.id)
        }
    }
}
