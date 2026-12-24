import SwiftUI
import AppKit
import UniformTypeIdentifiers

// MARK: - Item exibido nas listas

struct Item: Identifiable, Hashable {
    let path: String
    let name: String
    let size: Int64        // -1 = desconhecido (criado depois da análise)
    let isDir: Bool
    let mtime: Int32       // 0 = desconhecido
    let files: Int
    let note: String?
    var id: String { path }
    var url: URL { URL(fileURLWithPath: path, isDirectory: isDir) }
    var date: Date { Date(timeIntervalSince1970: TimeInterval(mtime)) }
    var folder: String { (path as NSString).deletingLastPathComponent }

    init(path: String, name: String, size: Int64, isDir: Bool, mtime: Int32, files: Int = 1, note: String? = nil) {
        self.path = path; self.name = name; self.size = size; self.isDir = isDir
        self.mtime = mtime; self.files = files; self.note = note
    }
    init(_ d: Dir, mtime: Int32 = 0) {
        let p = d.path
        self.init(path: p, name: d.parent == nil ? Fmt.rootName(p) : d.name, size: d.size, isDir: true, mtime: mtime, files: Int(d.files),
                  note: d.cloudOnly ? "só na nuvem" : d.denied ? "sem acesso" : nil)
    }
    init(_ f: BigFile) { self.init(path: f.path, name: f.name, size: f.size, isDir: false, mtime: f.mtime) }
}

enum Fmt {
    private static let bytes: ByteCountFormatter = {
        let f = ByteCountFormatter(); f.countStyle = .file; f.allowsNonnumericFormatting = false; return f
    }()
    static func size(_ b: Int64) -> String { b < 0 ? "—" : bytes.string(fromByteCount: b) }
    static func count(_ n: Int) -> String { n.formatted(.number) }
    static func files(_ n: Int) -> String { n == 1 ? "1 arquivo" : "\(count(n)) arquivos" }
    static func pct(_ part: Int64, _ total: Int64) -> String {
        guard total > 0, part > 0 else { return "0%" }
        let v = Double(part) / Double(total)
        return v < 0.01 ? "<1%" : v.formatted(.percent.precision(.fractionLength(0)))
    }
    static func rootName(_ p: String) -> String { p == "/" ? "Disco" : (p as NSString).lastPathComponent }
    static func short(_ p: String) -> String { (p as NSString).abbreviatingWithTildeInPath }
}

struct Volume: Identifiable {
    let path: String, name: String, total: Int64, free: Int64, purgeable: Int64
    var id: String { path }
    var used: Int64 { total - free }

    init?(path: String) {
        let keys: Set<URLResourceKey> = [.volumeNameKey, .volumeTotalCapacityKey, .volumeAvailableCapacityKey, .volumeAvailableCapacityForImportantUsageKey]
        guard let v = try? URL(fileURLWithPath: path).resourceValues(forKeys: keys), let t = v.volumeTotalCapacity, t > 0 else { return nil }
        self.path = path; name = v.volumeName ?? path
        total = Int64(t); free = Int64(v.volumeAvailableCapacity ?? 0)
        purgeable = max(0, (v.volumeAvailableCapacityForImportantUsage ?? 0) - free)
    }

    static func all() -> [Volume] {
        let urls = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: nil, options: .skipHiddenVolumes) ?? []
        return urls.compactMap { Volume(path: $0.path) }.sorted { $0.path == "/" && $1.path != "/" }
    }
}

// MARK: - Regras do que pode ir para o Lixo

enum Guardrail {
    static let home = NSHomeDirectory()
    private static let exact: Set<String> = {
        var s: Set<String> = ["/", "/Users", "/Applications", "/Library", "/opt", "/Volumes", "/usr", "/usr/local", "/private", "/private/tmp", home]
        for n in ["Library", "Desktop", "Documents", "Downloads", "Movies", "Music", "Pictures", "Public", "Applications", ".Trash"] { s.insert(home + "/" + n) }
        return s
    }()
    private static let trees = ["/System", "/bin", "/sbin", "/usr", "/private/etc", "/private/var", "/dev", "/cores"]

    /// Motivo para não mexer, ou nil se pode mover para o Lixo.
    static func reason(_ path: String) -> String? {
        if path.hasPrefix(home + "/.Trash/") || path.contains("/.Trashes/") { return "já está no Lixo" }
        if exact.contains(path) { return "é uma pasta essencial do macOS" }
        if trees.contains(where: { path == $0 || path.hasPrefix($0 + "/") }) && !path.hasPrefix("/usr/local/") { return "faz parte do sistema" }
        let parent = (path as NSString).deletingLastPathComponent
        if parent == "/" || parent == home + "/Library" || parent == "/Library" || parent == "/Volumes" || parent == "/Users" { return "é uma pasta essencial do macOS" }
        return nil
    }
}

// MARK: - Limpeza

struct CleanGroup: Identifiable {
    let id: String, title: String, detail: String, icon: String
    let caution: Bool
    var items: [Item]
    var total: Int64 { items.reduce(0) { $0 + max(0, $1.size) } }

    static func build(_ r: ScanResult) -> [CleanGroup] {
        r.lock.lock(); defer { r.lock.unlock() }
        let h = NSHomeDirectory()
        func children(_ p: String) -> [Item] {
            (r.find(p)?.dirs ?? []).filter { $0.size > 1_000_000 }.map { Item($0) }
        }
        func dirs(_ ps: [String]) -> [Item] {
            ps.compactMap { r.find($0) }.filter { $0.size > 1_000_000 }.map { Item($0) }
        }
        let dl = r.find(h + "/Downloads")
        let yearAgo = Int32(Date().timeIntervalSince1970) - 365 * 86400
        let trash = r.find(h + "/.Trash")
        let installers: Set<String> = ["dmg", "pkg", "iso", "xip", "ipsw"]
        // Pedaços de download de Chrome, Edge, Opera, Firefox e Safari. Só os parados há mais de 1 dia: um download em andamento muda o tempo todo.
        let pieces: Set<String> = ["crdownload", "opdownload", "part", "partial"]
        let dayAgo = Int32(Date().timeIntervalSince1970) - 86400
        func mine(_ p: String) -> Bool { p.hasPrefix(h + "/") && (!p.hasPrefix(h + "/Library/") || p.hasPrefix(h + "/Library/CloudStorage/")) && !p.contains(".app/") && !p.contains("/.") }
        var stuck: [Item] = r.allDirs.filter { $0.name.hasSuffix(".download") && $0.size > 1_000_000 }.compactMap { d in
            var s = Darwin.stat()
            let p = d.path
            return mine(p) && lstat(p, &s) == 0 && s.st_mtimespec.tv_sec < Int(dayAgo) ? Item(d, mtime: Int32(clamping: s.st_mtimespec.tv_sec)) : nil
        }
        var inst: [Item] = [], old: [Item] = []
        for f in r.bigFiles {
            if pieces.contains((f.name as NSString).pathExtension.lowercased()) {
                if f.mtime < dayAgo, mine(f.path) { stuck.append(Item(f)) }
                continue
            }
            if f.dir.name.hasSuffix(".download") { continue }      // já conta com a pasta do Safari
            let isInst = installers.contains((f.name as NSString).pathExtension.lowercased())
            let oldDL = dl != nil && f.mtime < yearAgo
            guard isInst || oldDL else { continue }
            if let trash, f.dir.isInside(trash) { continue }
            if isInst {
                let p = f.path
                if p.hasPrefix(h + "/") && !p.hasPrefix(h + "/Library/") && !p.contains(".app/") { inst.append(Item(f)) }
            } else if let dl, f.dir.isInside(dl) { old.append(Item(f)) }
        }
        let modules = r.allDirs.filter { d in
            guard d.name == "node_modules", d.size > 1_000_000 else { return false }
            var x = d.parent
            while let y = x {
                if y.name == "node_modules" || y.name == "Library" || y.name.hasSuffix(".app") || (y.name.hasPrefix(".") && y.parent != nil) { return false }
                x = y.parent
            }
            return true
        }.map { Item($0) }.filter { $0.path.hasPrefix(h + "/") }

        let x = h + "/Library/Developer"
        let all = [
            CleanGroup(id: "trash", title: "Lixo", detail: "Só libera espaço quando você esvazia o Lixo no Finder.", icon: "trash", caution: false,
                       items: trash.map { $0.size > 0 ? [Item($0)] : [] } ?? []),
            CleanGroup(id: "caches", title: "Caches de aplicativos", detail: "Os apps recriam quando precisam. Feche o app antes de remover o cache dele.", icon: "internaldrive", caution: false, items: children(h + "/Library/Caches")),
            CleanGroup(id: "logs", title: "Registros (logs)", detail: "Históricos de funcionamento e de falhas dos apps.", icon: "doc.text", caution: false, items: children(h + "/Library/Logs")),
            CleanGroup(id: "inst", title: "Instaladores", detail: "Arquivos .dmg, .pkg, .iso e .xip. Depois de instalar o app, normalmente não são mais necessários.", icon: "shippingbox", caution: false, items: inst),
            CleanGroup(id: "stuck", title: "Downloads interrompidos", detail: "Pedaços de downloads que pararam há mais de 1 dia. Não abrem. Se você ainda pretende continuar o download no navegador, não remova.", icon: "arrow.down.circle.dotted", caution: true, items: stuck),
            CleanGroup(id: "dev", title: "Caches de desenvolvimento", detail: "Compilações e pacotes baixados. São refeitos ou baixados de novo no próximo uso.", icon: "hammer", caution: false,
                       items: children(x + "/Xcode/DerivedData") + children(h + "/.cache") + dirs([x + "/Xcode/iOS DeviceSupport", x + "/CoreSimulator/Caches", h + "/.npm/_cacache", h + "/.gradle/caches", h + "/.cargo/registry", h + "/Library/pnpm/store", h + "/.bun/install/cache"])),
            CleanGroup(id: "modules", title: "Pastas node_modules", detail: "Dependências de projetos. Voltam com “npm install”.", icon: "cube", caution: true, items: modules),
            CleanGroup(id: "old", title: "Downloads com mais de 1 ano", detail: "Arquivos de 1 MB ou mais em Downloads, sem alteração há mais de 1 ano.", icon: "clock.arrow.circlepath", caution: true, items: old),
            CleanGroup(id: "xc", title: "Simuladores e arquivos do Xcode", detail: "Simuladores guardam dados de apps; Archives guardam versões que você publicou.", icon: "iphone", caution: true,
                       items: children(x + "/CoreSimulator/Devices") + children(x + "/Xcode/Archives")),
            CleanGroup(id: "ios", title: "Backups de iPhone e iPad", detail: "Só remova se tiver outro backup, por exemplo no iCloud.", icon: "externaldrive.badge.timemachine", caution: true, items: children(h + "/Library/Application Support/MobileSync/Backup")),
        ]
        return all.map { var g = $0; g.items.sort { $0.size > $1.size }; return g }.filter { !$0.items.isEmpty }
    }
}

// MARK: - Estado do app

enum Section: String, CaseIterable, Identifiable {
    case overview = "Visão geral", map = "Mapa", folders = "Pastas", files = "Maiores arquivos"
    case growth = "O que cresceu", forgotten = "Arquivos esquecidos", dups = "Duplicados"
    case caches = "Caches seguros", cleanup = "Limpeza"
    var id: String { rawValue }
    var icon: String {
        switch self {
        case .overview: "chart.pie"; case .map: "square.grid.3x3.square"; case .folders: "folder"; case .files: "doc.badge.arrow.up"
        case .growth: "chart.line.uptrend.xyaxis"; case .forgotten: "clock.arrow.circlepath"; case .dups: "square.on.square"
        case .caches: "checkmark.shield"; case .cleanup: "sparkles"
        }
    }
}

@MainActor @Observable
final class AppModel {
    enum Phase { case home, scanning, done }
    var phase = Phase.home
    var section: Section = .overview
    var volumes = Volume.all()
    var hasFullAccess = AppModel.checkFullAccess()

    var progress = Scanner.Progress()
    var scanTarget = "/"
    var scanTotal: Int64 = 0
    var waitingOn: String?      // leitura parada, quase sempre por um pedido de permissão
    @ObservationIgnored private var scanner: Scanner?
    @ObservationIgnored private var ticker: Timer?

    var result: ScanResult?
    var volume: Volume?
    var groups: [CleanGroup] = []
    var safeCaches: [SafeCache] = []
    let dups = DupModel()
    let growth = GrowthModel()
    private(set) var scannedFull = false      // a análise atual foi feita com Acesso Total ao Disco
    var revision = 0

    var current: Dir?
    var back: [Dir] = []
    var forward: [Dir] = []
    var search = ""

    var pendingTrash: [Item] = []
    var message: String?
    var trashedBytes: Int64 = 0
    var working = false

    static func checkFullAccess() -> Bool {
        let fd = Darwin.open(NSHomeDirectory() + "/Library/Application Support/com.apple.TCC/TCC.db", O_RDONLY)
        if fd >= 0 { close(fd); return true }
        return false
    }

    // Apps abertos: o cache deles fica bloqueado na página Caches seguros
    private(set) var runningIDs: Set<String> = []
    @ObservationIgnored private var watchers: [NSObjectProtocol] = []
    init() {
        updateRunning()
        for n in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification] {
            watchers.append(NSWorkspace.shared.notificationCenter.addObserver(forName: n, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.updateRunning() }
            })
        }
    }
    private func updateRunning() { runningIDs = Set(NSWorkspace.shared.runningApplications.compactMap { $0.bundleIdentifier?.lowercased() }) }
    func isRunning(_ id: String) -> Bool {
        let id = id.lowercased()
        return runningIDs.contains(id) || runningIDs.contains { $0.hasPrefix(id + ".") }
    }

    func refreshHome() {
        hasFullAccess = Self.checkFullAccess()
        volumes = Volume.all()
        if let v = volume { volume = Volume(path: v.path) }
    }

    // Análise
    func scan(_ path: String) {
        let vol = Volume.all().first { $0.path == path }
        volume = vol; scanTarget = path; scanTotal = vol?.used ?? 0
        progress = .init(); result = nil; dirIndex = (-1, [:]); catIndex = (-1, [:]); groups = []; safeCaches = []; search = ""
        back = []; forward = []; current = nil; trashedBytes = 0; section = .overview
        phase = .scanning; scannedFull = hasFullAccess
        dups.reset()
        // Sem Acesso Total ao Disco, o macOS pediria permissão app por app nessas pastas.
        let h = NSHomeDirectory()
        let skip = hasFullAccess ? [] : ["Containers", "Group Containers", "CloudStorage", "Mobile Documents"].map { h + "/Library/" + $0 }
        let s = Scanner(path: path, isVolume: vol != nil, skip: skip)
        scanner = s
        waitingOn = nil
        var lastChange = Date()
        ticker?.invalidate()
        ticker = Timer.scheduledTimer(withTimeInterval: 0.15, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                let p = s.snapshot()
                if p.dirs != self.progress.dirs { self.progress = p; lastChange = Date(); if self.waitingOn != nil { self.waitingOn = nil } }
                else if self.waitingOn == nil, Date().timeIntervalSince(lastChange) > 2.5 { self.waitingOn = s.pendingPath() }
            }
        }
        Task.detached(priority: .userInitiated) {
            let r = s.run()
            let g = r.map(CleanGroup.build) ?? []
            let c = r.map { SafeCache.build($0) } ?? []
            await MainActor.run { self.finish(s, r, g, c) }
        }
    }

    private func finish(_ s: Scanner, _ r: ScanResult?, _ g: [CleanGroup], _ c: [SafeCache]) {
        guard scanner === s else { return }
        ticker?.invalidate(); ticker = nil; scanner = nil
        guard let r else { phase = .home; return }
        result = r; groups = g; safeCaches = c; current = r.root; revision += 1; phase = .done
        if let v = volume { volume = Volume(path: v.path) }
        growth.scanned(r, full: scannedFull, free: volume?.free)
    }

    /// Volta na hora, mesmo que uma leitura ainda esteja presa em um pedido de permissão.
    func cancelScan() { scanner?.cancel(); scanner = nil; ticker?.invalidate(); ticker = nil; phase = .home; refreshHome() }
    func goHome() { dups.reset(); phase = .home; result = nil; dirIndex = (-1, [:]); catIndex = (-1, [:]); current = nil; back = []; forward = []; groups = []; safeCaches = []; search = ""; refreshHome() }

    func chooseFolder() {
        let p = NSOpenPanel()
        p.canChooseDirectories = true; p.canChooseFiles = false
        p.prompt = "Analisar"; p.message = "Escolha a pasta que você quer analisar"
        if p.runModal() == .OK, let u = p.url { scan(u.path) }
    }

    // Navegação
    func open(_ d: Dir) {
        search = ""
        if section != .map { section = .folders }   // no Mapa, a navegação continua no Mapa
        guard d !== current else { return }
        if let c = current { back.append(c) }
        forward = []; current = d
    }
    func open(path: String) { if let d = result?.find(path) { open(d) } }
    func goBack() { guard let d = back.popLast() else { return }; if let c = current { forward.append(c) }; current = d }
    func goForward() { guard let d = forward.popLast() else { return }; if let c = current { back.append(c) }; current = d }
    func goUp() { if let p = current?.parent { open(p) } }

    /// Arquivos de 1 MB ou mais, agrupados por pasta. Refeito só quando a árvore muda.
    @ObservationIgnored private var dirIndex: (revision: Int, map: [ObjectIdentifier: [BigFile]]) = (-1, [:])
    func filesByDir() -> [ObjectIdentifier: [BigFile]] {
        if dirIndex.revision != revision { dirIndex = (revision, Dictionary(grouping: result?.bigFiles ?? []) { ObjectIdentifier($0.dir) }) }
        return dirIndex.map
    }

    /// Tipo que mais pesa em cada pasta, pelos arquivos de 1 MB ou mais.
    @ObservationIgnored private var catIndex: (revision: Int, map: [ObjectIdentifier: Cat]) = (-1, [:])
    func mainCats() -> [ObjectIdentifier: Cat] {
        guard catIndex.revision != revision, let r = result else { return catIndex.map }
        let n = Cat.allCases.count
        var slot: [ObjectIdentifier: Int] = [:], sums: [Int64] = []
        for (_, files) in filesByDir() {
            var own = [Int64](repeating: 0, count: n)
            for f in files { own[Int(f.cat.rawValue)] += f.size }
            var d: Dir? = files[0].dir
            while let x = d, x !== r.root {
                let k = ObjectIdentifier(x)
                let i = slot[k] ?? { slot[k] = sums.count; sums.append(contentsOf: repeatElement(0, count: n)); return sums.count - n }()
                for c in 0..<n { sums[i + c] += own[c] }
                d = x.parent
            }
        }
        catIndex = (revision, slot.mapValues { i in Cat(rawValue: UInt8((0..<n).max { sums[i + $0] < sums[i + $1] }!))! })
        return catIndex.map
    }

    // Ações
    func reveal(_ items: [Item]) {
        let ok = items.filter { FileManager.default.fileExists(atPath: $0.path) }
        if ok.isEmpty { message = "Esse item não existe mais no disco. Analise de novo para atualizar."; return }
        NSWorkspace.shared.activateFileViewerSelecting(ok.map(\.url))
    }
    func openTrash() { NSWorkspace.shared.open(URL(fileURLWithPath: NSHomeDirectory() + "/.Trash")) }
    func copyPaths(_ items: [Item]) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(items.map(\.path).joined(separator: "\n"), forType: .string)
    }
    func openFullAccessSettings() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")!)
    }

    func askTrash(_ items: [Item]) {
        let blocked = items.compactMap { i in Guardrail.reason(i.path).map { "“\(i.name)” \($0)" } }
        if let b = blocked.first {
            message = "Não dá para mover para o Lixo: \(b)" + (blocked.count > 1 ? ", e mais \(blocked.count - 1)." : ".")
            return
        }
        // Se a pasta-mãe já está na seleção, o que está dentro vai junto.
        let paths = Set(items.map(\.path))
        pendingTrash = items.filter { i in
            var p = i.folder
            while p != "/" && !p.isEmpty { if paths.contains(p) { return false }; p = (p as NSString).deletingLastPathComponent }
            return true
        }
    }

    func confirmTrash() {
        let items = pendingTrash; pendingTrash = []
        guard let r = result, !items.isEmpty else { return }
        working = true
        Task.detached(priority: .userInitiated) {
            var done: [(Item, String?)] = [], errors: [String] = []
            for i in items {
                do {
                    var out: NSURL?
                    try FileManager.default.trashItem(at: i.url, resultingItemURL: &out)
                    done.append((i, out?.path))
                } catch { errors.append("\(i.name): \(error.localizedDescription)") }
            }
            await MainActor.run { [done, errors] in
                for (i, p) in done {
                    r.moved(path: i.path, isDir: i.isDir, size: max(0, i.size), to: p)
                    self.trashedBytes += max(0, i.size)
                }
                self.working = false; self.revision += 1
                self.dups.removed(done.map(\.0.path))
                if !errors.isEmpty {
                    self.message = "\(errors.count) de \(items.count) não foram para o Lixo:\n" + errors.prefix(4).joined(separator: "\n")
                }
            }
            let g = CleanGroup.build(r)
            let c = SafeCache.build(r)
            await MainActor.run { if self.result === r { self.groups = g; self.safeCaches = c } }
        }
    }

    // Consultas em segundo plano
    nonisolated static func contents(of path: String) -> [(name: String, isDir: Bool, size: Int64, mtime: Int32)] {
        BulkReader.disableCloudDownloads()
        let buf = UnsafeMutableRawPointer.allocate(byteCount: BulkReader.bufferSize, alignment: 16)
        defer { buf.deallocate() }
        var out: [(String, Bool, Int64, Int32)] = []
        _ = BulkReader.read(path, buffer: buf) { out.append(($0.string, $0.isDir, $0.size, $0.mtime)) }
        return out
    }

    static let folderLimit = 5000
    /// Lê a pasta ao vivo e junta com os totais já calculados.
    func loadItems(of d: Dir) async -> (items: [Item], hidden: Int) {
        let path = d.path
        let raw = await Task.detached(priority: .userInitiated) { Self.contents(of: path) }.value
        let known = Dictionary(d.dirs.map { ($0.name, $0) }, uniquingKeysWith: { a, _ in a })
        let prefix = path == "/" ? "/" : path + "/"
        var items: [Item] = raw.map { e in
            if e.isDir {
                if let k = known[e.name] { return Item(k, mtime: e.mtime) }
                return Item(path: prefix + e.name, name: e.name, size: -1, isDir: true, mtime: e.mtime, files: 0, note: "novo")
            }
            return Item(path: prefix + e.name, name: e.name, size: e.size, isDir: false, mtime: e.mtime)
        }
        items.sort { $0.size > $1.size }
        let hidden = max(0, items.count - Self.folderLimit)
        return (Array(items.prefix(Self.folderLimit)), hidden)
    }

    nonisolated static let filesLimit = 2000
    nonisolated static func filterFiles(_ r: ScanResult, cat: Cat?, minBytes: Int64, months: Int) -> (items: [Item], matches: Int, sum: Int64) {
        r.lock.lock(); defer { r.lock.unlock() }
        let newest = months == 0 ? Int32.max : Int32(Date().timeIntervalSince1970) - Int32(months) * 2_629_800
        var out: [Item] = [], n = 0, sum: Int64 = 0
        for f in r.bigFiles {
            if f.size < minBytes { break }
            if let cat, f.cat != cat { continue }
            if f.mtime > newest { continue }
            n += 1; sum += f.size
            if n <= filesLimit { out.append(Item(f)) }
        }
        return (out, n, sum)
    }

    nonisolated static func searchAll(_ r: ScanResult, _ q: String) -> [Item] {
        r.lock.lock(); defer { r.lock.unlock() }
        let opts: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive]
        var hits: [Dir] = [], n = 0
        for d in r.allDirs {
            n += 1
            if n & 4095 == 0 && Task.isCancelled { return [] }
            if d.name.range(of: q, options: opts) != nil { hits.append(d) }
        }
        hits.sort { $0.size > $1.size }
        var files: [BigFile] = []
        for f in r.bigFiles {
            if f.name.range(of: q, options: opts) != nil { files.append(f); if files.count == 500 { break } }
        }
        return (hits.prefix(500).map { Item($0) } + files.map { Item($0) }).sorted { $0.size > $1.size }
    }

    /// Pastas onde o espaço realmente está: desce enquanto o peso estiver nas subpastas.
    static func hotspots(_ r: ScanResult) -> [Dir] {
        var list = [r.root]
        for _ in 0..<14 {
            guard let i = list.indices.filter({ i in
                let d = list[i]
                let depth = d.chain.count
                return depth < 7 && (d.parent == nil || !d.name.contains(".")) && d.dirs.reduce(0) { $0 + $1.size } > d.size / 2
            }).max(by: { list[$0].size < list[$1].size }) else { break }
            let d = list.remove(at: i)
            list.append(contentsOf: d.dirs.filter { $0.size > r.root.size / 500 })
        }
        return Array(list.filter { $0 !== r.root }.sorted { $0.size > $1.size }.prefix(8))
    }
}

// MARK: - Ícones

@MainActor enum Icons {
    private static var cache: [String: NSImage] = [:]
    static func icon(_ i: Item) -> NSImage {
        let ext = (i.name as NSString).pathExtension.lowercased()
        if i.isDir {
            if ext == "app" || ext == "photoslibrary" { return get(i.path) { NSWorkspace.shared.icon(forFile: i.path) } }
            return get("/dir") { NSWorkspace.shared.icon(for: .folder) }
        }
        return get("." + ext) { NSWorkspace.shared.icon(for: UTType(filenameExtension: ext) ?? .data) }
    }
    private static func get(_ k: String, _ make: () -> NSImage) -> NSImage {
        if let c = cache[k] { return c }
        if cache.count > 600 { cache.removeAll() }
        let v = make(); cache[k] = v; return v
    }
}
