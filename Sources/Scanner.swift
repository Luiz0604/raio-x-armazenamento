import Foundation
import Darwin

// MARK: - Categorias

enum Cat: UInt8, CaseIterable, Identifiable {
    case video, image, audio, docs, apps, dev, appData, archive, system, other
    var id: UInt8 { rawValue }

    /// Extensão (até 8 letras, minúsculas, empacotada em UInt64) -> categoria.
    static let byExt: [UInt64: Cat] = {
        let groups: [(Cat, String)] = [
            (.video, "mp4 mov mkv avi m4v webm wmv flv mpg mpeg mts m2ts 3gp braw r3d mxf prproj drp fcpbundl"),
            (.image, "jpg jpeg png heic heif gif tiff tif bmp webp raw cr2 cr3 nef arw dng orf psd psb ai svg xcf afphoto afdesign icns ico sketch fig avif jxl"),
            (.audio, "mp3 wav aif aiff m4a flac ogg opus aac caf alac wma mid band logicx"),
            (.docs, "pdf doc docx xls xlsx ppt pptx pages numbers key txt rtf md csv epub mobi odt ods odp goodnote html apkg"),
            (.archive, "zip rar 7z tar gz tgz bz2 xz zst dmg pkg iso xip ipa apk cab jar img sparseim"),
            (.dev, "swift c h cpp hpp m mm js ts tsx jsx py rb go rs java kt o a dylib so class pyc json yml yaml toml lock sh map wasm rlib rmeta swiftmod pcm"),
        ]
        var d: [UInt64: Cat] = [:]
        for (c, s) in groups { for e in s.split(separator: " ") { d[pack(e.utf8)] = c } }
        return d
    }()

    static func pack<S: Sequence>(_ bytes: S) -> UInt64 where S.Element == UInt8 {
        var v: UInt64 = 0
        for b in bytes { v = v << 8 | UInt64(b >= 65 && b <= 90 ? b + 32 : b) }
        return v
    }

    static func of(_ name: String) -> Cat? {
        guard let dot = name.utf8.lastIndex(of: 46), dot != name.utf8.startIndex else { return nil }
        let ext = name.utf8[name.utf8.index(after: dot)...]
        return ext.count <= 8 ? byExt[pack(ext)] : nil
    }

    @inline(__always)
    static func of(name p: UnsafePointer<UInt8>, len: Int) -> Cat? {
        var i = len - 1
        let stop = max(0, len - 9)
        while i > stop {
            if p[i] == 46 {
                return byExt[pack(UnsafeBufferPointer(start: p + i + 1, count: len - i - 1))]
            }
            i -= 1
        }
        return nil
    }
}

// MARK: - Árvore (só pastas ficam na memória; arquivos pequenos são só somados)

final class Dir {
    var name: String
    unowned(unsafe) var parent: Dir?
    var dirs: [Dir] = []
    var size: Int64 = 0
    var files: Int32 = 0
    var denied = false
    var cloudOnly = false
    var forced: Cat?      // tudo aqui dentro conta nesta categoria
    var fallback: Cat     // usada quando a extensão não diz nada

    init(name: String, parent: Dir?, forced: Cat?, fallback: Cat) {
        self.name = name; self.parent = parent; self.forced = forced; self.fallback = fallback
    }

    var path: String {
        guard let parent else { return name }
        var parts = [name]
        var d = parent
        while let p = d.parent { parts.append(d.name); d = p }
        let base = d.name == "/" ? "" : d.name
        return base + "/" + parts.reversed().joined(separator: "/")
    }

    var chain: [Dir] {
        var out = [self]; var d = self
        while let p = d.parent { out.append(p); d = p }
        return out.reversed()
    }

    func isInside(_ other: Dir) -> Bool {
        var d: Dir? = self
        while let x = d { if x === other { return true }; d = x.parent }
        return false
    }
}

struct BigFile {
    var name: String
    var dir: Dir
    let size: Int64
    let mtime: Int32
    let cat: Cat
    var path: String { let p = dir.path; return p == "/" ? "/" + name : p + "/" + name }
}

final class ScanResult {
    static let bigFileMin: Int64 = 1_000_000
    let root: Dir
    var allDirs: [Dir]
    var bigFiles: [BigFile]          // >= 1 MB, do maior para o menor
    let cats: [Int64]
    let denied: Int
    let duration: TimeInterval
    let isVolume: Bool
    /// Protege a árvore: tarefas em segundo plano leem, só a main thread altera.
    let lock = NSLock()

    init(root: Dir, allDirs: [Dir], bigFiles: [BigFile], cats: [Int64], denied: Int, duration: TimeInterval, isVolume: Bool) {
        self.root = root; self.allDirs = allDirs; self.bigFiles = bigFiles
        self.cats = cats; self.denied = denied; self.duration = duration; self.isVolume = isVolume
    }

    func find(_ path: String) -> Dir? {
        let base = root.name
        if path == base { return root }
        let prefix = base == "/" ? "/" : base + "/"
        guard path.hasPrefix(prefix) else { return nil }
        var d = root
        for c in path.dropFirst(prefix.count).split(separator: "/") {
            guard let n = d.dirs.first(where: { $0.name == c }) else { return nil }
            d = n
        }
        return d
    }

    /// Atualiza a árvore depois que `path` foi para `newPath` (no Lixo).
    func moved(path: String, isDir: Bool, size: Int64, to newPath: String?) {
        lock.lock(); defer { lock.unlock() }
        let newParent = newPath.flatMap { find(($0 as NSString).deletingLastPathComponent) }
        let newName = newPath.map { ($0 as NSString).lastPathComponent }
        guard let oldParent = find((path as NSString).deletingLastPathComponent) else { return }
        let name = (path as NSString).lastPathComponent

        func add(_ s: Int64, _ n: Int32, from d: Dir?) {
            var d = d
            while let x = d { x.size += s; x.files += n; d = x.parent }
        }
        if isDir {
            guard let i = oldParent.dirs.firstIndex(where: { $0.name == name }) else { return }
            let dir = oldParent.dirs.remove(at: i)
            add(-dir.size, -dir.files, from: oldParent)
            if let newParent, let newName {
                dir.name = newName; dir.parent = newParent
                newParent.dirs.append(dir)
                add(dir.size, dir.files, from: newParent)
            } else {
                bigFiles.removeAll { $0.dir.isInside(dir) }
                allDirs.removeAll { $0.isInside(dir) }
            }
        } else {
            add(-size, -1, from: oldParent)
            let i = bigFiles.firstIndex { $0.dir === oldParent && $0.name == name }
            if let newParent, let newName {
                add(size, 1, from: newParent)
                if let i { bigFiles[i].dir = newParent; bigFiles[i].name = newName }
            } else if let i { bigFiles.remove(at: i) }
        }
    }
}

// MARK: - Leitura de uma pasta em lote (getattrlistbulk)

struct RawEntry {
    let name: UnsafePointer<UInt8>
    let nameLen: Int
    let isDir: Bool
    let size: Int64       // espaço ocupado no disco
    let mtime: Int32
    let flags: UInt32
    let fileID: UInt64
    let dev: Int32
    let links: UInt32
    var string: String { String(decoding: UnsafeBufferPointer(start: name, count: nameLen), as: UTF8.self) }
}

enum BulkReader {
    static let bufferSize = 256 * 1024
    static let dataless: UInt32 = 0x4000_0000   // SF_DATALESS: só existe na nuvem

    /// Impede que a leitura baixe arquivos do iCloud/Google Drive nesta thread.
    static func disableCloudDownloads() {
        _ = setiopolicy_np(3 /* VFS_MATERIALIZE_DATALESS_FILES */, IOPOL_SCOPE_THREAD, 1 /* OFF */)
    }

    /// Retorna 0 ou o errno.
    static func read(_ path: String, buffer buf: UnsafeMutableRawPointer, _ body: (RawEntry) -> Void) -> Int32 {
        let fd = open(path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        if fd < 0 { return errno }
        defer { close(fd) }

        var al = attrlist()
        al.bitmapcount = 5
        al.commonattr = 0x8000_0000 | 0x2000_0000 | 0x1 | 0x2 | 0x8 | 0x400 | 0x40000 | 0x200_0000
        al.fileattr = 0x1 | 0x4   // nº de hard links, espaço realmente ocupado

        while true {
            let n = getattrlistbulk(fd, &al, buf, bufferSize, 0)
            if n == 0 { return 0 }
            if n < 0 { if errno == EINTR { continue }; return errno }
            var entry = UnsafeRawPointer(buf)
            for _ in 0..<n {
                let length = Int(entry.loadUnaligned(as: UInt32.self))
                var p = entry + 4
                let common = p.loadUnaligned(as: UInt32.self)
                let fileA = p.loadUnaligned(fromByteOffset: 12, as: UInt32.self)
                p += 20
                var err: UInt32 = 0
                if common & 0x2000_0000 != 0 { err = p.loadUnaligned(as: UInt32.self); p += 4 }
                var name = UnsafePointer<UInt8>(bitPattern: 1)!, nameLen = 0
                if common & 0x1 != 0 {
                    let off = Int(p.loadUnaligned(as: Int32.self))
                    nameLen = max(0, Int(p.loadUnaligned(fromByteOffset: 4, as: UInt32.self)) - 1)
                    name = (p + off).assumingMemoryBound(to: UInt8.self)
                    p += 8
                }
                var dev: Int32 = 0, type: UInt32 = 0, mtime = 0, flags: UInt32 = 0, id: UInt64 = 0
                if common & 0x2 != 0 { dev = p.loadUnaligned(as: Int32.self); p += 4 }
                if common & 0x8 != 0 { type = p.loadUnaligned(as: UInt32.self); p += 4 }
                if common & 0x400 != 0 { mtime = p.loadUnaligned(as: Int.self); p += 16 }
                if common & 0x40000 != 0 { flags = p.loadUnaligned(as: UInt32.self); p += 4 }
                if common & 0x200_0000 != 0 { id = p.loadUnaligned(as: UInt64.self); p += 8 }
                var links: UInt32 = 1, size: Int64 = 0
                if fileA & 0x1 != 0 { links = p.loadUnaligned(as: UInt32.self); p += 4 }
                if fileA & 0x4 != 0 { size = p.loadUnaligned(as: Int64.self) }
                if err == 0 && nameLen > 0 {
                    body(RawEntry(name: name, nameLen: nameLen, isDir: type == 2, size: size,
                                  mtime: Int32(clamping: mtime), flags: flags, fileID: id, dev: dev, links: links))
                }
                entry += length
            }
        }
    }
}

// MARK: - Varredura paralela

final class Scanner: @unchecked Sendable {
    struct Progress { var bytes: Int64 = 0; var files = 0; var dirs = 0; var path = "" }

    private let cond = NSCondition()
    private var stack: [Dir] = []
    private var active = 0
    private var cancelled = false
    private var progress = Progress()
    private var allDirs: [Dir] = []
    private var bigFiles: [BigFile] = []
    private var cats = [Int64](repeating: 0, count: Cat.allCases.count)
    private var denied = 0
    private var inflight: [Int: Dir] = [:]
    private let linkLock = NSLock()
    private var seenLinks = Set<UInt64>()

    private let rootPath: String
    private let isVolume: Bool
    private let skip: Set<String>
    private let home = NSHomeDirectory()
    private let threads = max(4, min(10, ProcessInfo.processInfo.activeProcessorCount))

    /// `skip`: pastas que não devem ser abertas (contam como "sem acesso").
    init(path: String, isVolume: Bool, skip extra: [String] = []) {
        rootPath = path; self.isVolume = isVolume
        protected = Set(extra)
        // Outros volumes montados não pertencem a este disco. Isso também evita contar
        // /System/Volumes/Data duas vezes (ele já aparece em /Users, /Applications...).
        var s: Set<String> = ["/dev", "/.vol", "/.nofollow", "/.resolve"]
        var mounts: UnsafeMutablePointer<statfs>?
        let n = getmntinfo_r_np(&mounts, MNT_NOWAIT)
        if n > 0, let mounts {
            for i in 0..<Int(n) {
                let p = withUnsafePointer(to: &mounts[i].f_mntonname) {
                    $0.withMemoryRebound(to: CChar.self, capacity: Int(MAXPATHLEN)) { String(cString: $0) }
                }
                if p != "/" { s.insert(p) }
            }
            free(mounts)
        }
        s.remove(path)
        skip = s
    }
    private let protected: Set<String>

    func cancel() { cond.lock(); cancelled = true; cond.broadcast(); cond.unlock() }
    /// Pasta que ainda está sendo lida; útil quando o macOS segura a leitura para pedir permissão.
    func pendingPath() -> String? { cond.lock(); defer { cond.unlock() }; return inflight.values.first?.path }
    func snapshot() -> Progress { cond.lock(); defer { cond.unlock() }; return progress }

    /// Bloqueia até terminar. nil se cancelado.
    func run() -> ScanResult? {
        let start = Date()
        let root = Dir(name: rootPath, parent: nil, forced: nil, fallback: .other)
        classifyRoot(root)
        stack = [root]; allDirs = [root]
        let group = DispatchGroup()
        for n in 0..<threads {
            group.enter()
            let t = Thread { self.work(n); group.leave() }
            t.qualityOfService = .userInitiated
            t.start()
        }
        group.wait()
        if cancelled { return nil }
        // Pais entram antes dos filhos: somar de trás para frente fecha os totais.
        for d in allDirs.reversed() { if let p = d.parent { p.size += d.size; p.files += d.files } }
        bigFiles.sort { $0.size > $1.size }
        return ScanResult(root: root, allDirs: allDirs, bigFiles: bigFiles, cats: cats, denied: denied,
                          duration: Date().timeIntervalSince(start), isVolume: isVolume)
    }

    private func classifyRoot(_ root: Dir) {
        guard rootPath != "/" else { return }
        var cur = ""
        for c in rootPath.split(separator: "/") {
            cur += "/" + c
            let (f, b) = classify(name: String(c), path: cur, forced: root.forced, fallback: root.fallback)
            root.forced = f; root.fallback = b
        }
    }

    private func classify(name: String, path: String, forced: Cat?, fallback: Cat) -> (Cat?, Cat) {
        if let forced { return (forced, fallback) }
        if name.hasSuffix(".app") { return (.apps, fallback) }
        if name.hasSuffix(".photoslibrary") { return (.image, fallback) }
        if name.hasSuffix(".fcpbundle") { return (.video, fallback) }
        if name == "node_modules" || name == ".git" { return (.dev, fallback) }
        switch path {
        case "/System", "/usr", "/bin", "/sbin", "/private", "/Library", "/cores": return (.system, .system)
        case "/opt", home + "/Library/Developer": return (.dev, .dev)
        case home + "/Library": return (nil, .appData)
        default: return (nil, fallback)
        }
    }

    private func work(_ worker: Int) {
        BulkReader.disableCloudDownloads()
        let buf = UnsafeMutableRawPointer.allocate(byteCount: BulkReader.bufferSize, alignment: 16)
        defer { buf.deallocate() }
        var myCats = [Int64](repeating: 0, count: Cat.allCases.count)
        var myBig: [BigFile] = []
        var myDenied = 0
        var batch: [Dir] = [], found: [Dir] = []

        while true {
            cond.lock()
            while stack.isEmpty && active > 0 && !cancelled { cond.wait() }
            if cancelled || stack.isEmpty { cond.broadcast(); cond.unlock(); break }
            let take = max(1, min(8, stack.count / threads))
            batch.removeAll(keepingCapacity: true)
            batch.append(contentsOf: stack.suffix(take)); stack.removeLast(take)
            active += 1
            inflight[worker] = batch.last
            cond.unlock()

            found.removeAll(keepingCapacity: true)
            var bytes: Int64 = 0, files = 0, lastPath = ""
            for dir in batch {
                let path = dir.path
                lastPath = path
                if skip.contains(path) { continue }
                if protected.contains(path) { dir.denied = true; myDenied += 1; continue }
                let firstChild = found.count
                var own: Int64 = 0, count: Int32 = 0
                let err = BulkReader.read(path, buffer: buf) { e in
                    if e.isDir {
                        let name = e.string
                        let nearTop = dir.forced == nil
                        let (f, b) = nearTop
                            ? classify(name: name, path: path == "/" ? "/" + name : path + "/" + name, forced: nil, fallback: dir.fallback)
                            : (dir.forced, dir.fallback)
                        let d = Dir(name: name, parent: dir, forced: f, fallback: b)
                        if e.flags & BulkReader.dataless != 0 { d.cloudOnly = true; dir.dirs.append(d); return }
                        found.append(d)
                        return
                    }
                    count += 1
                    if e.size == 0 { return }
                    if e.links > 1 {   // hard link: conta uma vez só
                        let key = e.fileID ^ (UInt64(UInt32(bitPattern: e.dev)) << 48)
                        linkLock.lock(); let new = seenLinks.insert(key).inserted; linkLock.unlock()
                        if !new { return }
                    }
                    own += e.size
                    let cat = dir.forced ?? Cat.of(name: e.name, len: e.nameLen) ?? dir.fallback
                    myCats[Int(cat.rawValue)] += e.size
                    if e.size >= ScanResult.bigFileMin {
                        myBig.append(BigFile(name: e.string, dir: dir, size: e.size, mtime: e.mtime, cat: cat))
                    }
                }
                if err == EPERM || err == EACCES { dir.denied = true; myDenied += 1 }
                dir.size = own; dir.files = count
                if found.count > firstChild { dir.dirs.append(contentsOf: found[firstChild...]) }
                bytes += own; files += Int(count)
            }

            cond.lock()
            stack.append(contentsOf: found)
            allDirs.append(contentsOf: found)
            active -= 1
            inflight[worker] = nil
            progress.bytes += bytes; progress.files += files; progress.dirs += batch.count; progress.path = lastPath
            if found.count > 1 || (active == 0 && stack.isEmpty) { cond.broadcast() }
            else if !found.isEmpty { cond.signal() }
            cond.unlock()
        }

        cond.lock()
        for i in cats.indices { cats[i] += myCats[i] }
        bigFiles.append(contentsOf: myBig); denied += myDenied
        cond.unlock()
    }
}
