import SwiftUI
import AppKit
import CryptoKit

// MARK: - Histórico das análises (fica só neste Mac)

struct Snapshot: Codable {
    var target: String
    var date: Date
    var full: Bool               // feita com Acesso Total ao Disco
    var free: Int64?
    var total: Int64
    var dirs: [String: Int64]    // caminho a partir do alvo -> tamanho
}

struct SnapshotRef: Identifiable, Hashable {
    let url: URL, date: Date, full: Bool
    var id: URL { url }
}

enum History {
    /// Pastas menores que isso não entram no histórico.
    static let floor: Int64 = 5_000_000
    static let keep = 60

    static func base(home: String = NSHomeDirectory()) -> URL {
        URL(fileURLWithPath: home + "/Library/Application Support/Raio-X Armazenamento/Historico", isDirectory: true)
    }
    static func folder(_ target: String, base: URL) -> URL {
        base.appendingPathComponent(SHA256.hash(data: Data(target.utf8)).prefix(8).map { String(format: "%02x", $0) }.joined(), isDirectory: true)
    }

    static func make(_ r: ScanResult, full: Bool, free: Int64?, date: Date) -> Snapshot {
        r.lock.lock(); defer { r.lock.unlock() }
        var out: [String: Int64] = [:]
        func go(_ d: Dir, _ p: String) {
            for c in d.dirs where c.size >= floor { let q = p.isEmpty ? c.name : p + "/" + c.name; out[q] = c.size; go(c, q) }
        }
        go(r.root, "")
        return Snapshot(target: r.root.name, date: date, full: full, free: free, total: r.root.size, dirs: out)
    }

    static func save(_ s: Snapshot, base: URL) throws {
        let dir = folder(s.target, base: base)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let enc = PropertyListEncoder(); enc.outputFormat = .binary
        let data = try (enc.encode(s) as NSData).compressed(using: .lzfse) as Data
        let url = dir.appendingPathComponent("\(Int(s.date.timeIntervalSince1970))-\(s.full ? "t" : "p").raiox")
        try data.write(to: url, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        prune(list(s.target, base: base), now: s.date)
    }

    static func list(_ target: String, base: URL) -> [SnapshotRef] {
        ((try? FileManager.default.contentsOfDirectory(at: folder(target, base: base), includingPropertiesForKeys: nil)) ?? []).compactMap { u in
            let p = u.deletingPathExtension().lastPathComponent.split(separator: "-")
            guard u.pathExtension == "raiox", p.count == 2, let t = TimeInterval(p[0]) else { return nil }
            return SnapshotRef(url: u, date: Date(timeIntervalSince1970: t), full: p[1] == "t")
        }.sorted { $0.date > $1.date }
    }

    /// De dias passados fica só a última análise de cada dia; no total, as 60 mais recentes.
    static func excess(_ all: [SnapshotRef], now: Date, calendar: Calendar = .current) -> [SnapshotRef] {
        var days = Set<String>(), kept = 0
        return all.sorted { $0.date > $1.date }.filter { s in
            let new = calendar.isDate(s.date, inSameDayAs: now) || days.insert("\(calendar.startOfDay(for: s.date).timeIntervalSince1970)-\(s.full)").inserted
            if new { kept += 1 }
            return !new || kept > keep
        }
    }
    private static func prune(_ all: [SnapshotRef], now: Date) { for s in excess(all, now: now) { try? FileManager.default.removeItem(at: s.url) } }

    static func load(_ ref: SnapshotRef) -> Snapshot? {
        guard let d = try? Data(contentsOf: ref.url), let raw = try? (d as NSData).decompressed(using: .lzfse) as Data else { return nil }
        return try? PropertyListDecoder().decode(Snapshot.self, from: raw)
    }
}

// MARK: - Comparação

struct Change: Identifiable, Hashable {
    enum Kind { case whole, loose, new, gone }
    let path: String, name: String, kind: Kind
    let before: Int64, now: Int64, delta: Int64     // em "loose", delta é só dos itens pequenos e soltos
    var id: String { path }
}

enum Growth {
    private final class Old { var size: Int64 = 0; var kids: [String: Old] = [:] }

    /// Atribui cada byte que mudou à pasta mais funda em que a mudança chega a `min`.
    /// Assim, mudanças que se anulam (um item que trocou de pasta) aparecem nos dois lados.
    static func compare(_ r: ScanResult, _ s: Snapshot, min: Int64) -> [Change] {
        let old = Old(); old.size = s.total
        for (p, size) in s.dirs {
            var n = old
            for c in p.split(separator: "/") { let k = String(c); if n.kids[k] == nil { n.kids[k] = Old() }; n = n.kids[k]! }
            n.size = size
        }
        r.lock.lock(); defer { r.lock.unlock() }
        var out: [Change] = []

        /// Devolve o que mudou aqui dentro e ainda não foi atribuído a nenhuma pasta.
        func go(_ d: Dir?, _ o: Old?, _ path: String, _ name: String, _ depth: Int) -> Int64 {
            let now = d?.size ?? 0, before = o?.size ?? 0, delta = now - before
            if d?.denied == true { return 0 }                      // não deu para ler agora: não é mudança
            if depth > 0, d == nil || o == nil || isUnit(d, path, name, depth) {
                guard abs(delta) >= min else { return delta }
                out.append(Change(path: path, name: name, kind: d == nil ? .gone : o == nil ? .new : .whole, before: before, now: now, delta: delta))
                return 0
            }
            var rest = delta, found = false
            let mine = Dictionary((d?.dirs ?? []).filter { $0.size >= History.floor || o?.kids[$0.name] != nil }.map { ($0.name, $0) }, uniquingKeysWith: { a, _ in a })
            for k in Set(mine.keys).union(o!.kids.keys) {
                let kd = mine[k], ko = o!.kids[k]
                let left = go(kd, ko, path == "/" ? "/" + k : path + "/" + k, k, depth + 1)
                let part = (kd?.size ?? 0) - (ko?.size ?? 0)
                rest += left - part
                if left != part { found = true }
            }
            guard abs(rest) >= min else { return rest }
            out.append(Change(path: path, name: name, kind: found ? .loose : .whole, before: before, now: now, delta: rest))
            return 0
        }
        _ = go(r.root, old, r.root.name, Fmt.rootName(r.root.name), 0)
        return out.sorted { abs($0.delta) > abs($1.delta) }
    }

    /// Pastas mostradas inteiras: descer nelas só daria nomes sem sentido.
    private static func isUnit(_ d: Dir?, _ path: String, _ name: String, _ depth: Int) -> Bool {
        guard let d else { return true }
        if let f = d.forced { return f == .system ? depth >= 3 : name != "Developer" && name != "opt" }
        if ["photoslibrary", "fcpbundle", "bundle", "sparsebundle", "download"].contains((name as NSString).pathExtension.lowercased()) { return true }
        // Biblioteca/Caches/com.app, Biblioteca/Application Support/App…
        let lib = NSHomeDirectory() + "/Library/"
        if path.hasPrefix(lib) {
            let parts = path.dropFirst(lib.count).split(separator: "/")
            if parts[0] == "CloudStorage" || parts[0] == "Mobile Documents" { return false }
            return parts.count >= 2
        }
        return name.hasPrefix(".") && depth > 1
    }
}

@MainActor @Observable
final class GrowthModel {
    private(set) var refs: [SnapshotRef] = []
    private(set) var changes: [Change] = []
    private(set) var base: Snapshot?
    private(set) var ready = false
    private(set) var takenAt = Date()
    var selected: SnapshotRef?
    @ObservationIgnored var folder = History.base()

    /// Guarda a análise que acabou de terminar e escolhe com o que comparar.
    func scanned(_ r: ScanResult, full: Bool, free: Int64?, date: Date = Date()) {
        refs = []; changes = []; base = nil; ready = false; selected = nil; takenAt = date
        let folder = folder
        Task.detached(priority: .utility) {
            let old = History.list(r.root.name, base: folder)
            try? History.save(History.make(r, full: full, free: free, date: date), base: folder)
            let kept = old.filter { FileManager.default.fileExists(atPath: $0.url.path) }
            await MainActor.run {
                guard self.takenAt == date else { return }
                self.refs = kept
                // Análises refeitas em seguida não servem de comparação: prefere uma de 12 horas atrás ou mais.
                let same = kept.filter { $0.full == full }
                self.selected = same.first { date.timeIntervalSince($0.date) > 12 * 3600 } ?? same.first ?? kept.first
                if self.selected == nil { self.ready = true }
            }
        }
    }
    func compare(_ r: ScanResult, min: Int64) async {
        guard let ref = selected else { return }
        let cached = base
        let out = await Task.detached(priority: .userInitiated) { () -> (Snapshot, [Change])? in
            guard let s = cached?.date == ref.date ? cached : History.load(ref) else { return nil }
            return (s, Growth.compare(r, s, min: min))
        }.value
        guard !Task.isCancelled, selected == ref else { return }
        (base, changes) = (out?.0, out?.1 ?? []); ready = true
    }
    func eraseHistory() { try? FileManager.default.removeItem(at: folder); refs = []; changes = []; base = nil; selected = nil; ready = true }
}

// MARK: - Página

struct GrowthView: View {
    @Environment(AppModel.self) private var model
    @AppStorage("growthMinMB") private var minMB = 50
    @State private var shrank = false
    @State private var confirmErase = false

    var body: some View {
        let g = model.growth
        Group {
            if !g.ready { ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity) }
            else if g.selected == nil {
                ContentUnavailableView("Ainda não há com o que comparar", systemImage: "chart.line.uptrend.xyaxis",
                                       description: Text("Esta análise ficou guardada neste Mac. Quando você analisar “\(model.volume?.name ?? Fmt.rootName(model.scanTarget))” de novo, esta página mostra o que cresceu e o que diminuiu."))
            } else if let b = g.base { results(g, b) }
            else { ContentUnavailableView("Não deu para ler essa análise", systemImage: "exclamationmark.triangle", description: Text("O arquivo do histórico pode estar danificado. Escolha outra data ou apague o histórico.")) }
        }
        .task(id: "\(g.selected?.url.path ?? "")-\(minMB)-\(model.revision)") { if let r = model.result { await g.compare(r, min: Int64(minMB) * 1_000_000) } }
        .alert("Apagar o histórico de análises?", isPresented: $confirmErase) {
            Button("Apagar histórico", role: .destructive) { g.eraseHistory() }
            Button("Cancelar", role: .cancel) {}
        } message: { Text("Seus arquivos não mudam. As próximas análises começam um histórico novo.") }
    }

    private func signed(_ b: Int64) -> String { (b < 0 ? "−" : "+") + Fmt.size(abs(b)) }
    private func day(_ d: Date) -> String { d.formatted(date: .abbreviated, time: .shortened) }

    private func results(_ g: GrowthModel, _ b: Snapshot) -> some View {
        @Bindable var g = g
        let now = model.result?.root.size ?? 0
        let up = g.changes.filter { $0.delta > 0 }, down = g.changes.filter { $0.delta < 0 }
        let list = shrank ? down : up
        return VStack(spacing: 0) {
            HStack(alignment: .center, spacing: 16) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(now == b.total ? "Mesmo tamanho" : signed(now - b.total)).font(.system(size: 28, weight: .semibold)).monospacedDigit()
                    Text("nos arquivos desde \(day(b.date))." + (b.free.flatMap { f in model.volume.map { " Espaço livre: era \(Fmt.size(f)), agora \(Fmt.size($0.free))." } } ?? ""))
                        .foregroundStyle(.secondary).lineLimit(2)
                }
                Spacer(minLength: 12)
                Picker("Comparar com", selection: $g.selected) { ForEach(g.refs) { Text(day($0.date)).tag(SnapshotRef?.some($0)) } }.fixedSize()
                Menu { Button("Apagar histórico…") { confirmErase = true } } label: { Image(systemName: "ellipsis.circle") }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().accessibilityLabel("Mais opções")
            }
            .padding(.horizontal, 20).padding(.top, 14).padding(.bottom, 8)
            HStack(spacing: 14) {
                Picker("Mostrar", selection: $shrank) {
                    Text("Cresceu (\(Fmt.size(up.reduce(0) { $0 + $1.delta })))").tag(false)
                    Text("Diminuiu (\(Fmt.size(down.reduce(0) { $0 - $1.delta })))").tag(true)
                }
                .pickerStyle(.segmented).labelsHidden().fixedSize()
                Picker("Mudança", selection: $minMB) {
                    Text("10 MB ou mais").tag(10); Text("50 MB ou mais").tag(50); Text("500 MB ou mais").tag(500); Text("1 GB ou mais").tag(1000)
                }.fixedSize()
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 20).padding(.bottom, 10)
            if g.selected?.full != model.scannedFull {
                Label("Uma das análises foi feita sem o Acesso Total ao Disco. Parte da diferença pode ser só o que ela não conseguiu ler.", systemImage: "exclamationmark.triangle")
                    .font(.callout).foregroundStyle(.orange).lineLimit(2).frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 20).padding(.bottom, 10)
            }
            Divider()
            if list.isEmpty {
                ContentUnavailableView(shrank ? "Nada diminuiu tanto assim" : "Nada cresceu tanto assim", systemImage: "equal.circle",
                                       description: Text("Nenhuma pasta mudou \(minMB >= 1000 ? "1 GB" : "\(minMB) MB") ou mais desde essa data."))
            } else {
                List(list) { row($0) }
            }
        }
    }

    private func row(_ c: Change) -> some View {
        let item = Item(path: c.path, name: c.name, size: c.now, isDir: true, mtime: 0)
        return HStack(spacing: 10) {
            Button { if c.kind != .gone { model.open(path: c.path) } } label: {
                HStack(spacing: 10) {
                    Image(nsImage: Icons.icon(item)).resizable().frame(width: 22, height: 22).accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(c.name).lineLimit(1).truncationMode(.middle)
                        Text(Fmt.short((c.path as NSString).deletingLastPathComponent)).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                    }
                    Spacer(minLength: 10)
                    VStack(alignment: .trailing, spacing: 1) {
                        Text(signed(c.delta)).monospacedDigit().fontWeight(.medium)
                        Text(note(c)).font(.caption).foregroundStyle(.secondary).monospacedDigit()
                    }
                    .fixedSize()
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain).disabled(c.kind == .gone).help(c.path)
            RevealButton(item: item).opacity(c.kind == .gone ? 0 : 1).disabled(c.kind == .gone)
        }
        .padding(.vertical, 3)
        .contextMenu { if c.kind != .gone { ItemMenu(items: [item]) { NSWorkspace.shared.open($0.url) } } }
    }

    private func note(_ c: Change) -> String {
        switch c.kind {
        case .whole: "era \(Fmt.size(c.before)), agora \(Fmt.size(c.now))"
        case .loose: "em arquivos soltos e pastas menores"
        case .new: "pasta nova"
        case .gone: "saiu daqui"
        }
    }
}
