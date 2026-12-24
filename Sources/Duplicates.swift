import Foundation
import CryptoKit
import Darwin

// MARK: - Modelo

struct DupCopy: Identifiable, Hashable {
    /// mine: documento ou mídia da pessoa. program: peça de programa, jogo ou projeto, ou tipo que o app não conhece. backup: pasta com nome de backup.
    enum Place { case mine, program, backup, app, installed, cloud }
    let item: Item
    let place: Place
    let locked: Bool          // não pode ser marcada (protegida, ou já faz parte de uma pasta repetida acima)
    let cloneKey: String      // igual entre clones APFS, que dividem o mesmo espaço no disco
    let stamp: String         // retrato do arquivo/pasta na hora da comparação
    var id: String { item.path }
    /// O que um app guarda para si nunca pode ser marcado: apagar uma cópia pode estragar os dados dele.
    var removable: Bool { !locked && place != .app }

    static func place(of p: String, home h: String = NSHomeDirectory()) -> Place {
        if p.hasPrefix(h + "/Library/CloudStorage/") || p.hasPrefix(h + "/Library/Mobile Documents/") { return .cloud }
        if p.hasPrefix(h + "/Library/") || p.hasPrefix(h + "/.") || p.hasPrefix("/opt/") || p.contains("/drive_c/") || p.contains("/steamapps/") { return .app }
        if p.hasPrefix("/Applications/") || p.hasPrefix(h + "/Applications/") { return .installed }
        return .mine
    }
}

struct DupGroup: Identifiable {
    enum Kind: String, CaseIterable, Identifiable { case mine = "Seus arquivos", backup = "Com backup ou nuvem", program = "Programas e jogos"; var id: Self { self } }

    let id: String
    let isFolder: Bool
    let size: Int64                       // de cada cópia
    var copies: [DupCopy] { didSet { refresh() } }
    /// "Seus arquivos" só quando há duas cópias pessoais: nuvem, backup e pasta de app não contam como garantia.
    private(set) var kind = Kind.program
    /// Quanto as cópias extras ocupam. Clones contam uma vez só.
    private(set) var reclaimable: Int64 = 0
    /// A cópia que a sugestão deixa no lugar: uma das pessoais, de preferência a mais antiga e fora de Downloads.
    private(set) var keep: DupCopy
    /// Só documento ou mídia da pessoa, quando outra cópia pessoal fica e o espaço volta de verdade.
    private(set) var suggested: [DupCopy] = []

    init(id: String, isFolder: Bool, size: Int64, copies: [DupCopy]) {
        self.id = id; self.isFolder = isFolder; self.size = size; self.copies = copies; keep = copies[0]
        refresh()
    }

    func isClone(_ c: DupCopy) -> Bool { copies.contains { $0.id != c.id && $0.cloneKey == c.cloneKey } }

    private mutating func refresh() {
        guard !copies.isEmpty else { return }
        let mine = copies.filter { $0.place == .mine }
        if mine.count > 1 && mine.contains(where: { !$0.locked }) { kind = .mine }
        else { kind = copies.contains { $0.place == .cloud || $0.place == .backup } ? .backup : .program }
        reclaimable = Int64(max(0, Set(copies.map(\.cloneKey)).count - 1)) * size
        func rank(_ c: DupCopy) -> (Int, Int, Int, Int32, Int) {
            let base = (c.item.name as NSString).deletingPathExtension
            let looksCopied = base.range(of: #"(?i)( copy| c[óo]pia| de c[óo]pia|\(\d+\)| \d)( \d+)?$"#, options: .regularExpression) != nil
            return (c.place != .mine ? 2 : c.locked ? 0 : 1, c.item.path.contains("/Downloads/") ? 1 : 0, looksCopied ? 1 : 0, c.item.mtime, c.item.path.count)
        }
        let best = copies.map { ($0, rank($0)) }.min { $0.1 < $1.1 }!.0
        keep = best
        suggested = kind == .mine ? copies.filter { $0.id != best.id && $0.removable && $0.place == .mine && $0.cloneKey != best.cloneKey } : []
    }
}

// MARK: - Busca

/// Compara conteúdo, nunca só nome ou tamanho:
/// 1. mesmo tamanho exato  2. três amostras iguais  3. SHA-256 do arquivo inteiro.
final class DupScanner: @unchecked Sendable {
    struct Progress { var phase = "Preparando"; var done: Int64 = 0; var total: Int64 = 0; var path = ""; var found = 0; var reclaim: Int64 = 0 }

    private struct Entry { let path: String, name: String, dir: Dir; let alloc: Int64; var size: Int64 = 0; var stamp = ""; var clone: UInt64 = 0; var mtime: Int32 }

    private let result: ScanResult
    private let ignored: [String]
    private let home: String
    private let lock = NSLock()
    private var progress = Progress()
    private var stopped = false
    private var cancelled = false

    init(result: ScanResult, ignored: [String], home: String = NSHomeDirectory()) { self.result = result; self.ignored = ignored; self.home = home }

    func snapshot() -> Progress { lock.lock(); defer { lock.unlock() }; return progress }
    /// Para de ler e devolve o que já foi confirmado.
    func stop() { lock.lock(); stopped = true; lock.unlock() }
    /// Para e não devolve nada.
    func cancel() { lock.lock(); stopped = true; cancelled = true; lock.unlock() }
    private var folderCache: [String: Bool] = [:]     // pasta -> tem cara de programa ou projeto
    private var isStopped: Bool { lock.lock(); defer { lock.unlock() }; return stopped }
    private func update(_ f: (inout Progress) -> Void) { lock.lock(); f(&progress); lock.unlock() }

    static func isIgnored(_ path: String, _ list: [String]) -> Bool { list.contains { path == $0 || path.hasPrefix($0 + "/") } }

    /// nil se foi cancelada.
    func run() -> [DupGroup]? {
        var entries = candidates()

        // 1. Tamanho exato
        let meta = Self.parallel(entries.count) { i -> Entry? in self.isStopped ? nil : self.stat(entries[i]) }
        entries = meta.compactMap { $0 }
        var sets = Dictionary(grouping: entries.indices) { entries[$0].size }.values.filter { $0.count > 1 }

        // 2. Amostras do começo, meio e fim
        var idx = sets.flatMap { $0 }
        update { $0.phase = "Separando candidatos"; $0.total = Int64(idx.count) }
        let quick = Self.parallel(idx.count) { k -> String? in
            if self.isStopped { return nil }
            let h = Self.hash(entries[idx[k]].path, size: entries[idx[k]].size, sample: true) { _ in true }
            self.update { $0.done += 1 }
            return h
        }
        sets = Dictionary(grouping: idx.indices.filter { quick[$0] != nil }) { "\(entries[idx[$0]].size)-\(quick[$0]!)" }.values
            .map { $0.map { idx[$0] } }.filter { $0.count > 1 }

        // 3. Conteúdo inteiro, dos maiores para os menores
        sets.sort { entries[$0[0]].size > entries[$1[0]].size }
        idx = sets.flatMap { $0 }
        let total = idx.reduce(Int64(0)) { $0 + entries[$1].size }
        update { $0.phase = "Comparando conteúdo"; $0.done = 0; $0.total = total }
        var setOf: [Int] = []
        for (n, s) in sets.enumerated() { setOf += Array(repeating: n, count: s.count) }
        var seen: [Int: [String: Int]] = [:]
        let full = Self.parallel(idx.count, threads: 4) { k -> String? in
            let e = entries[idx[k]]
            if self.isStopped { return nil }
            self.update { $0.path = e.path }
            guard let h = Self.hash(e.path, size: e.size, sample: false, { n in self.update { $0.done += Int64(n) }; return !self.isStopped }),
                  Self.fileStamp(e.path) == e.stamp else { return nil }   // mudou durante a leitura
            self.lock.lock()
            let c = (seen[setOf[k]]?[h] ?? 0) + 1
            seen[setOf[k], default: [:]][h] = c
            if c == 2 { self.progress.found += 1 }
            if c >= 2 { self.progress.reclaim += e.alloc }
            self.lock.unlock()
            return h
        }
        lock.lock(); let dead = cancelled; lock.unlock()
        if dead { return nil }

        var content: [Int: String] = [:]     // entrada -> conteúdo confirmado e repetido
        for g in Dictionary(grouping: idx.indices.filter { full[$0] != nil }, by: { "\(entries[idx[$0]].size)-\(full[$0]!)" }) where g.value.count > 1 {
            for k in g.value { content[idx[k]] = g.key }
        }
        update { $0.phase = "Conferindo pastas inteiras"; $0.path = ""; $0.total = 0 }
        let (folders, roots) = folderGroups(entries, content)
        lock.lock(); let gone = cancelled; lock.unlock()
        if gone { return nil }

        // Arquivos que não fazem parte de uma pasta repetida
        var out = folders
        for (key, ids) in Dictionary(grouping: content.keys, by: { content[$0]! }) {
            let visible = ids.filter { i in entries[i].dir.forced == nil }
            let outside = visible.filter { !Self.inside(entries[$0].path, roots) }
            let within = ids.filter { Self.inside(entries[$0].path, roots) }.min { entries[$0].path < entries[$1].path }
            guard !outside.isEmpty, outside.count + (within == nil ? 0 : 1) > 1 else { continue }
            var copies = outside.map { copy(entries[$0], locked: false) }
            if let within { copies.append(copy(entries[within], locked: true)) }
            copies.sort { $0.item.path < $1.item.path }
            out.append(DupGroup(id: key, isFolder: false, size: copies.map(\.item.size).max()!, copies: copies))
        }
        return out.sorted { ($0.reclaimable, $0.size, $1.id) > ($1.reclaimable, $1.size, $0.id) }
    }

    private static func inside(_ p: String, _ roots: Set<String>) -> Bool {
        if roots.isEmpty { return false }
        var x = p
        while let i = x.lastIndex(of: "/"), i > x.startIndex { x = String(x[..<i]); if roots.contains(x) { return true } }
        return false
    }

    private func copy(_ e: Entry, locked: Bool) -> DupCopy {
        DupCopy(item: Item(path: e.path, name: e.name, size: e.alloc, isDir: false, mtime: e.mtime), place: place(e.path, ownProgram: !Self.personal(e.name)),
                locked: locked || Guardrail.reason(e.path) != nil, cloneKey: String(e.clone), stamp: e.stamp)
    }

    private func candidates() -> [Entry] {
        result.lock.lock(); defer { result.lock.unlock() }
        let trash = result.find(home + "/.Trash")
        var paths: [ObjectIdentifier: String?] = [:]      // nil = pasta fora da busca
        return result.bigFiles.compactMap { f in
            let k = ObjectIdentifier(f.dir)
            if paths[k] == nil {
                let p = f.dir.path
                // Sistema, fototecas e bibliotecas de vídeo ficam de fora
                let skip = [.system, .image, .video].contains(f.dir.forced) || (trash.map { f.dir.isInside($0) } ?? false) || p.contains("/.Trashes") || Self.isIgnored(p, ignored)
                paths[k] = .some(skip ? nil : p)
            }
            guard let dir = paths[k] ?? nil else { return nil }
            let path = dir == "/" ? "/" + f.name : dir + "/" + f.name
            return Self.isIgnored(path, ignored) ? nil : Entry(path: path, name: f.name, dir: f.dir, alloc: f.size, mtime: f.mtime)
        }
    }

    private func stat(_ e: Entry) -> Entry? {
        var s = Darwin.stat()
        guard lstat(e.path, &s) == 0, s.st_mode & S_IFMT == S_IFREG, s.st_nlink == 1, s.st_size > 0, s.st_flags & BulkReader.dataless == 0 else { return nil }
        var e = e
        e.size = s.st_size; e.stamp = Self.stamp(s)
        var al = attrlist(); al.bitmapcount = 5; al.forkattr = 0x100   // ATTR_CMNEXT_CLONEID
        var b = [UInt8](repeating: 0, count: 32)
        if getattrlist(e.path, &al, &b, 32, 0x21) == 0 { e.clone = b.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 4, as: UInt64.self) } }
        if e.clone == 0 { e.clone = UInt64(s.st_ino) }
        return e
    }

    // MARK: Pastas inteiras

    /// Uma pasta só é "repetida" se tudo dentro dela for igual: nomes, estrutura e conteúdo, inclusive os arquivos pequenos.
    private func folderGroups(_ entries: [Entry], _ content: [Int: String]) -> ([DupGroup], Set<String>) {
        struct Member { let path: String, name: String, size: Int64, files: Int, usable: Bool, weight: Int64, height: Int, clone: String }
        struct Sig { var key: String; var weight: Int64; var height: Int; var clone: String }
        var known: [String: (String, String)] = [:]   // caminho -> (retrato, conteúdo)
        for (i, c) in content { known[entries[i].path] = (entries[i].stamp, c) }

        result.lock.lock()
        var filesIn: [ObjectIdentifier: [Int]] = [:]
        for i in entries.indices { filesIn[ObjectIdentifier(entries[i].dir), default: []].append(i) }
        var bigCount: [ObjectIdentifier: Int] = [:]
        for f in result.bigFiles { bigCount[ObjectIdentifier(f.dir), default: 0] += 1 }
        var sigs: [ObjectIdentifier: Sig?] = [:]
        var bySig: [String: [Dir]] = [:]
        for d in result.allDirs.reversed() {          // filhos antes dos pais
            let k = ObjectIdentifier(d), own = filesIn[k] ?? []
            var parts: [String] = [], clones: [String] = [], weight: Int64 = 0, height = 0
            var ok = !d.denied && !d.cloudOnly && own.count == (bigCount[k] ?? 0)
            for i in own where ok {
                guard let c = content[i] else { ok = false; break }
                parts.append("f\(entries[i].name)\0\(c)"); clones.append("\(entries[i].name)\0\(entries[i].clone)"); weight += entries[i].size
            }
            for c in d.dirs where ok {
                guard let s = sigs[ObjectIdentifier(c)] ?? nil else { ok = false; break }
                parts.append("d\(c.name)\0\(s.key)"); clones.append("\(c.name)\0\(s.clone)"); weight += s.weight; height = max(height, s.height + 1)
            }
            guard ok else { sigs[k] = .some(nil); continue }
            if weight == 0 { sigs[k] = Sig(key: "leve", weight: 0, height: height, clone: "leve"); continue }   // só arquivos pequenos: a conferência no disco compara
            let s = Sig(key: Self.digest(parts), weight: weight, height: height, clone: Self.digest(clones))
            sigs[k] = s
            if weight > 0 { bySig[s.key, default: []].append(d) }
        }
        var groups: [[Member]] = []
        for ds in bySig.values where ds.count > 1 {
            groups.append(ds.map { d in
                let outer = d.parent
                let usable = outer != nil && outer!.forced == nil && d.forced != .dev
                let sig = sigs[ObjectIdentifier(d)]!!
                return Member(path: d.path, name: d.name, size: d.size, files: Int(d.files), usable: usable, weight: sig.weight, height: sig.height, clone: sig.clone)
            })
        }
        groups.sort { a, b in a[0].weight != b[0].weight ? a[0].weight > b[0].weight : a[0].height > b[0].height }   // pastas de fora primeiro
        result.lock.unlock()

        var out: [DupGroup] = [], roots = Set<String>()
        for g in groups {
            lock.lock(); let dead = cancelled; lock.unlock()
            if dead { break }
            let outside = g.filter { !Self.inside($0.path, roots) && $0.usable && Guardrail.reason($0.path) == nil }
            let within = g.first { Self.inside($0.path, roots) }
            guard !outside.isEmpty, outside.count + (within == nil ? 0 : 1) > 1 else { continue }
            update { $0.path = outside[0].path }
            let members = outside + (within.map { [$0] } ?? [])
            let walked = Self.parallel(members.count, threads: 4) { Self.walk(members[$0].path, known: known) }
            var equal: [String: [Int]] = [:]
            for n in members.indices { if let c = walked[n]?.content { equal[c, default: []].append(n) } }
            for same in equal.values where same.count > 1 {
                var copies: [DupCopy] = []
                for n in same {
                    let m = members[n]
                    var s = Darwin.stat(); lstat(m.path, &s)
                    let item = Item(path: m.path, name: m.name, size: m.size, isDir: true, mtime: Int32(clamping: s.st_mtimespec.tv_sec), files: m.files)
                    copies.append(DupCopy(item: item, place: place(m.path, ownProgram: walked[n]!.program), locked: m.path == within?.path, cloneKey: m.clone, stamp: walked[n]!.stamp))
                }
                copies.sort { $0.item.path < $1.item.path }
                guard copies.contains(where: { !$0.locked }) else { continue }
                out.append(DupGroup(id: "pasta:" + copies[0].id, isFolder: true, size: copies.map(\.item.size).max()!, copies: copies))
                for c in copies where !c.locked { roots.insert(c.id) }
            }
        }
        return (out, roots)
    }

    /// Percorre a pasta de verdade no disco. `known == nil` só tira o retrato, sem ler conteúdo.
    private static func walk(_ root: String, known: [String: (String, String)]?) -> (content: String?, stamp: String, program: Bool)? {
        var parts: [String] = [], stamps: [String] = [], ok = true, program = false
        func go(_ rel: String) {
            let dir = rel.isEmpty ? root : root + "/" + rel
            guard let names = try? FileManager.default.contentsOfDirectory(atPath: dir) else { ok = false; return }
            for n in names.sorted() where n != ".DS_Store" {
                let r = rel.isEmpty ? n : rel + "/" + n, p = root + "/" + r
                if !program { program = marksProgram(n) }
                var s = Darwin.stat()
                guard lstat(p, &s) == 0, s.st_flags & BulkReader.dataless == 0 else { ok = false; return }
                switch s.st_mode & S_IFMT {
                case S_IFDIR: parts.append("d" + r); go(r); if !ok { return }
                case S_IFLNK: parts.append("l\(r)\0\((try? FileManager.default.destinationOfSymbolicLink(atPath: p)) ?? "")")
                case S_IFREG:
                    let st = stamp(s)
                    stamps.append(r + "\0" + st)
                    if s.st_size >= 1_000_000 && !personal(n) { program = true }
                    guard let known else { continue }
                    if let k = known[p], k.0 == st { parts.append("f\(r)\0\(k.1)") }
                    else if s.st_size == 0 { parts.append("f\(r)\0vazio") }
                    else if let h = hash(p, size: s.st_size, sample: false, { _ in true }) { parts.append("f\(r)\0\(s.st_size)-\(h)") }
                    else { ok = false; return }
                default: ok = false; return
                }
            }
        }
        go("")
        return ok ? (known == nil ? nil : digest(parts), digest(stamps), program) : nil
    }

    // MARK: Programa ou arquivo pessoal?

    private static let kinds: Set<Cat> = [.video, .image, .audio, .docs, .archive]
    private static let roms: Set<String> = ["nsp", "xci", "nsz", "cso", "chd", "gba", "nds", "3ds", "cia", "wbfs", "rvz", "pkg"]
    static func personal(_ name: String) -> Bool {
        if name.lowercased().hasSuffix(".nii.gz") { return false }      // exame usado por programa
        if let c = Cat.of(name) { return kinds.contains(c) }
        return roms.contains((name as NSString).pathExtension.lowercased())
    }
    private static let markNames: Set<String> = [".git", ".svn", "package.json", "pyvenv.cfg", "requirements.txt", "pyproject.toml", "setup.py", "Cargo.toml", "go.mod", "Makefile",
                                                 "CMakeLists.txt", "Package.swift", "Info.plist", "Contents", "site-packages", "node_modules", "venv", ".venv", "drive_c", "index.html", "eboot.bin", "param.sfo",
                                                 "Larian Studios", "My Games", "Saved Games", "Paradox Interactive", "Rockstar Games", "Electronic Arts", "WB Games", "Ubisoft"]
    private static let markExts: Set<String> = ["exe", "dll", "dylib", "so", "pck", "rpa", "rpyc", "assets", "pak", "app", "framework", "xcodeproj", "sln", "unity3d", "x86_64",
                                                "py", "js", "ts", "tsx", "jsx", "swift", "c", "cpp", "h", "java", "rs", "go", "rb", "php", "dm", "dme", "dmb", "css"]
    static func marksProgram(_ name: String) -> Bool { markNames.contains(name) || markExts.contains((name as NSString).pathExtension.lowercased()) }

    /// Olha as pastas acima do item. Casa, Mesa, Documentos etc. não contam, porque costumam misturar de tudo.
    func place(_ path: String, ownProgram: Bool) -> DupCopy.Place {
        let p = DupCopy.place(of: path, home: home)
        guard p == .mine else { return p }
        if ownProgram { return .program }
        var dir = (path as NSString).deletingLastPathComponent, backup = false
        while dir.count > 1, dir != home, !(dir as NSString).deletingLastPathComponent.isEmpty {
            let up = (dir as NSString).deletingLastPathComponent, name = (dir as NSString).lastPathComponent
            if name.hasPrefix(".") { return .program }
            if up == home && ["Desktop", "Documents", "Downloads", "Movies", "Music", "Pictures", "Public"].contains(name) { break }
            if name.range(of: "backup|bkp|c[óo]pia de seguran[çc]a", options: [.regularExpression, .caseInsensitive]) != nil { backup = true }
            lock.lock(); let known = folderCache[dir]; lock.unlock()
            let isProgram = known ?? (Self.marksProgram(name) || ((try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? []).contains(where: Self.marksProgram))
            if known == nil { lock.lock(); folderCache[dir] = isProgram; lock.unlock() }
            if isProgram { return .program }
            dir = up
        }
        let own = (path as NSString).lastPathComponent
        return backup || own.range(of: "backup|bkp", options: [.regularExpression, .caseInsensitive]) != nil ? .backup : .mine
    }

    // MARK: Apoio

    /// O item continua igual ao que foi comparado?
    static func unchanged(_ c: DupCopy) -> Bool {
        c.item.isDir ? walk(c.item.path, known: nil)?.stamp == c.stamp : fileStamp(c.item.path) == c.stamp
    }

    private static func stamp(_ s: Darwin.stat) -> String { "\(s.st_size)-\(s.st_mtimespec.tv_sec).\(s.st_mtimespec.tv_nsec)-\(s.st_ino)" }
    private static func fileStamp(_ p: String) -> String? { var s = Darwin.stat(); return lstat(p, &s) == 0 ? stamp(s) : nil }
    private static func digest(_ parts: [String]) -> String {
        var h = SHA256()
        for p in parts.sorted() { h.update(data: Data(p.utf8)); h.update(data: Data([0, 1])) }
        return Data(h.finalize()).base64EncodedString()
    }

    private static func hash(_ path: String, size: Int64, sample: Bool, _ tick: (Int) -> Bool) -> String? {
        let fd = open(path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        _ = fcntl(fd, F_NOCACHE, 1)      // não expulsa da memória o que outros apps estão usando
        let block = sample ? 64 * 1024 : 4 * 1024 * 1024
        let buf = UnsafeMutableRawPointer.allocate(byteCount: block, alignment: 16384)
        defer { buf.deallocate() }
        var h = SHA256()
        if sample {
            for off in [0, max(0, size / 2), max(0, size - Int64(block))] {
                let n = pread(fd, buf, block, off)
                if n < 0 { return nil }
                h.update(bufferPointer: UnsafeRawBufferPointer(start: buf, count: n))
            }
        } else {
            var got: Int64 = 0
            while true {
                let n = Darwin.read(fd, buf, block)
                if n < 0 { if errno == EINTR { continue }; return nil }
                if n == 0 { break }
                h.update(bufferPointer: UnsafeRawBufferPointer(start: buf, count: n))
                got += Int64(n)
                if !tick(n) { return nil }
            }
            if got != size { return nil }
        }
        return Data(h.finalize()).base64EncodedString()
    }

    private static func parallel<T>(_ n: Int, threads: Int = 8, _ body: @escaping (Int) -> T?) -> [T?] {
        guard n > 0 else { return [] }
        var out = [T?](repeating: nil, count: n), next = 0
        let lock = NSLock(), group = DispatchGroup()
        for _ in 0..<min(threads, n) {
            group.enter()
            let t = Thread {
                BulkReader.disableCloudDownloads()
                while true {
                    lock.lock(); let i = next; next += 1; lock.unlock()
                    if i >= n { break }
                    let v = autoreleasepool { body(i) }
                    lock.lock(); out[i] = v; lock.unlock()
                }
                group.leave()
            }
            t.stackSize = 4 << 20       // pastas muito fundas
            t.qualityOfService = .utility
            t.start()
        }
        group.wait()
        return out
    }
}
