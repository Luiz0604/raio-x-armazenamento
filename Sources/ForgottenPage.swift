import SwiftUI
import AppKit
import CoreServices

// MARK: - Arquivos grandes sem uso há muito tempo

enum Forgotten {
    static let minBytes: Int64 = 10_000_000
    private static let limit = 4000
    /// Quando este Mac foi configurado (ou recebeu os dados do anterior).
    static var macSetup: Date? { (try? FileManager.default.attributesOfItem(atPath: "/private/var/db/.AppleSetupDone"))?[.creationDate] as? Date }

    /// Documentos, mídia e compactados da pessoa. A data é a mais recente entre modificar, chegar à pasta e abrir.
    /// Programas, projetos, nuvem e backups ficam de fora: estar parado ali é normal.
    static func find(_ r: ScanResult, ignored: [String], home: String = NSHomeDirectory(), now: Date = Date(), setup: Date? = macSetup) -> [Item] {
        let newest = Int32(clamping: Int(now.timeIntervalSince1970) - 365 * 86400)
        var list: [(path: String, name: String, size: Int64, mtime: Int32)] = []
        r.lock.lock()
        let trash = r.find(home + "/.Trash")
        for f in r.bigFiles {
            if f.size < minBytes || list.count >= limit { break }
            guard f.mtime < newest, f.dir.forced == nil, DupScanner.personal(f.name) else { continue }
            if let trash, f.dir.isInside(trash) { continue }
            let p = f.path
            if p.contains("/.") || DupScanner.isIgnored(p, ignored) || Guardrail.reason(p) != nil { continue }
            list.append((p, f.name, f.size, f.mtime))
        }
        r.lock.unlock()

        let judge = DupScanner(result: r, ignored: ignored, home: home)
        var out = [Item?](repeating: nil, count: list.count)
        let lock = NSLock()
        DispatchQueue.concurrentPerform(iterations: list.count) { i in
            let f = list[i]
            guard judge.place(f.path, ownProgram: false) == .mine else { return }
            let used = max(f.mtime, lastUse(f.path, setup))
            guard used < newest else { return }
            let item = Item(path: f.path, name: f.name, size: f.size, isDir: false, mtime: used)
            lock.lock(); out[i] = item; lock.unlock()
        }
        return out.compactMap { $0 }
    }

    /// Quando chegou à pasta ou foi aberto pela última vez. Leituras feitas por programas não contam.
    private static func lastUse(_ path: String, _ setup: Date?) -> Int32 {
        let u = URL(fileURLWithPath: path)
        let v = try? u.resourceValues(forKeys: [.addedToDirectoryDateKey, .creationDateKey])
        // Ao trocar de Mac, tudo "chega" no dia da configuração. Essa data não diz nada sobre uso.
        let moved = setup.map { s in { (d: Date) in d > s - 86400 && d < s + 3 * 86400 } } ?? { _ in false }
        var d = [v?.addedToDirectoryDate, v?.creationDate].compactMap { $0 }.filter { !moved($0) }.max() ?? .distantPast
        if let m = MDItemCreateWithURL(nil, u as CFURL), let o = MDItemCopyAttribute(m, kMDItemLastUsedDate) as? Date { d = max(d, o) }
        return Int32(clamping: Int(max(0, d.timeIntervalSince1970)))
    }
}

struct ForgottenView: View {
    @Environment(AppModel.self) private var model
    @AppStorage("forgottenYears") private var years = 1
    @AppStorage("forgottenMinMB") private var minMB = 50
    @State private var all: [Item] = []
    @State private var loaded = -1
    @State private var selection: Set<String> = []

    var body: some View {
        let newest = Int32(clamping: Int(Date().timeIntervalSince1970) - years * 365 * 86400)
        let items = all.filter { $0.mtime < newest && $0.size >= Int64(minMB) * 1_000_000 }
        VStack(spacing: 0) {
            if loaded != model.revision && all.isEmpty { ProgressView("Conferindo quando cada arquivo foi usado").frame(maxWidth: .infinity, maxHeight: .infinity) }
            else {
                HStack(spacing: 16) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(Fmt.size(items.reduce(0) { $0 + $1.size })).font(.system(size: 28, weight: .semibold))
                        Text("em \(Fmt.files(items.count)) que você não abre nem altera há mais de \(years == 1 ? "1 ano" : "\(years) anos"). Programas, nuvem e backups ficam de fora.")
                            .foregroundStyle(.secondary).lineLimit(2)
                    }
                    Spacer(minLength: 12)
                    Picker("Sem uso", selection: $years) { Text("Há mais de 1 ano").tag(1); Text("Há mais de 2 anos").tag(2); Text("Há mais de 3 anos").tag(3); Text("Há mais de 5 anos").tag(5) }.labelsHidden().fixedSize()
                    Picker("Tamanho", selection: $minMB) { Text("10 MB ou mais").tag(10); Text("50 MB ou mais").tag(50); Text("500 MB ou mais").tag(500); Text("1 GB ou mais").tag(1000) }.labelsHidden().fixedSize()
                }
                .padding(.horizontal, 20).padding(.vertical, 14)
                Divider()
                if items.isEmpty { ContentUnavailableView("Nada esquecido por aqui", systemImage: "checkmark.circle", description: Text("Nenhum arquivo seu com esse tamanho está parado há tanto tempo.")) }
                else { ItemTable(items: items, showPath: true, dateTitle: "Último uso", selection: $selection) }
            }
        }
        .task(id: model.revision) {
            guard let r = model.result else { return }
            let rev = model.revision, ignored = model.dups.ignored
            let out = await Task.detached(priority: .userInitiated) { Forgotten.find(r, ignored: ignored) }.value
            if !Task.isCancelled { all = out; loaded = rev }
        }
    }
}
