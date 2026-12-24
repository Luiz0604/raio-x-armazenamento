import SwiftUI
import AppKit

/// Um app ou ferramenta e as pastas de cache dele que podem ser apagadas sem perder dados.
struct SafeCache: Identifiable {
    enum Kind { case app, tool, leftover }
    let id: String            // bundle id do dono, ou o caminho no caso de ferramentas
    let kind: Kind
    let title: String
    let effect: String        // o que acontece depois de apagar
    let appPath: String?
    var items: [Item]
    var total: Int64 { items.reduce(0) { $0 + max(0, $1.size) } }

    struct AppInfo { let name: String, id: String, path: String }

    /// Regras: só entra o que tem dono conhecido e que ele recria sozinho. Na dúvida, fica de fora
    /// (continua visível em Limpeza). Exemplos do que NÃO entra mesmo estando em "Caches":
    /// JetBrains e Android Studio (histórico local), pypoetry (ambientes), deno (bancos locais).
    static func build(_ r: ScanResult, home h: String = NSHomeDirectory(), apps given: [AppInfo]? = nil) -> [SafeCache] {
        let apps = given ?? installedApps()
        var byID: [String: AppInfo] = [:], byName: [String: AppInfo] = [:]
        for a in apps { byID[a.id.lowercased()] = a; byName[a.name.lowercased()] = a }
        func app(id: String) -> AppInfo? {
            if let a = byID[id.lowercased()] { return a }
            guard given == nil, let u = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id), !u.path.contains("/.Trash/") else { return nil }
            let a = AppInfo(name: u.deletingPathExtension().lastPathComponent, id: id, path: u.path)
            byID[id.lowercased()] = a
            return a
        }
        /// "com.x.App.helper" e "com.x.App.ShipIt" pertencem a "com.x.App".
        func owner(_ name: String) -> AppInfo? {
            var parts = name.split(separator: ".")
            guard parts.count >= 2 else { return nil }
            if let a = app(id: name) { return a }
            while parts.count > 3 { parts.removeLast(); if let a = app(id: parts.joined(separator: ".")) { return a } }
            return nil
        }

        r.lock.lock(); defer { r.lock.unlock() }
        var out: [String: SafeCache] = [:]
        func add(_ d: Dir, _ a: AppInfo) {
            guard d.size > 0, !d.denied else { return }
            out[a.id, default: SafeCache(id: a.id, kind: .app, title: a.name, effect: effect(a.id), appPath: a.path, items: [])].items.append(Item(d))
        }

        // 1. ~/Library/Caches: pasta com o identificador (ou apelido conhecido) de um app instalado
        for d in r.find(h + "/Library/Caches")?.dirs ?? [] where !isApple(d.name) && !blocked.contains(d.name.lowercased()) {
            if let sub = nested[d.name] {
                for (name, id) in sub { if let x = d.dirs.first(where: { $0.name == name }), let a = app(id: id) { add(x, a) } }
            } else if let id = alias[d.name] {
                if let a = app(id: id) { add(d, a) }
            } else if let a = owner(d.name) {
                add(d, a)
            } else if looksLikeBundleID(d.name), d.size > 1_000_000, !d.denied {
                out["sobra:" + d.name] = SafeCache(id: "sobra:" + d.name, kind: .leftover, title: d.name,
                                                   effect: "Não achei o app dono. Pode ser sobra de um app removido ou parte de outro.", appPath: nil, items: [Item(d)])
            }
        }

        // 2. Caches de apps feitos com Chromium/Electron. Cookies, logins e dados offline ficam em outras pastas.
        for top in r.find(h + "/Library/Application Support")?.dirs ?? [] {
            var roots: [(Dir, AppInfo)] = []
            if let sub = nested[top.name] {
                for (name, id) in sub { if let x = top.dirs.first(where: { $0.name == name }), let a = app(id: id) { roots.append((x, a)) } }
            } else if let a = alias[top.name].flatMap(app(id:)) ?? byName[top.name.lowercased()] ?? owner(top.name) { roots.append((top, a)) }
            for (root, a) in roots where !isApple(a.id) {
                func walk(_ d: Dir, _ depth: Int) {
                    let chromium = d.dirs.contains { $0.name == "GPUCache" || $0.name == "Code Cache" }
                    for c in d.dirs {
                        if chromium && chromiumCaches.contains(c.name) { add(c, a) }
                        else if depth < 3 { walk(c, depth + 1) }
                    }
                }
                walk(root, 0)
                if a.id == "com.valvesoftware.steam", let s = root.dirs.first(where: { $0.name == "steamapps" })?.dirs.first(where: { $0.name == "shadercache" }) { add(s, a) }
            }
        }

        // 3. Apps da App Store guardam o cache dentro do próprio contêiner
        for c in r.find(h + "/Library/Containers")?.dirs ?? [] where !isApple(c.name) {
            guard let a = owner(c.name), let k = r.find(h + "/Library/Containers/" + c.name + "/Data/Library/Caches") else { continue }
            for d in k.dirs where !isApple(d.name) { add(d, a) }
        }

        // 4. Ferramentas de desenvolvimento, uma a uma
        for t in tools {
            guard let d = r.find(h + "/" + t.path), d.size > 0, !d.denied else { continue }
            out[t.path] = SafeCache(id: t.path, kind: .tool, title: t.title, effect: t.effect, appPath: nil, items: [Item(d)])
        }

        return out.values.filter { $0.total > 1_000_000 }
            .map { var s = $0; s.items.sort { $0.size > $1.size }; return s }
            .sorted { $0.total > $1.total }
    }

    // MARK: Listas

    private static func isApple(_ n: String) -> Bool { n.lowercased().hasPrefix("com.apple.") }
    private static let blocked: Set<String> = ["jetbrains", "pypoetry", "deno", "io.sentry", "com.plausiblelabs.crashreporter.data", "com.breakpad.crash_report_sender", "ms-playwright"]
    private static let alias = ["Steam": "com.valvesoftware.steam", "Firefox": "org.mozilla.firefox", "discord": "com.hnc.Discord",
                                "Code": "com.microsoft.VSCode", "heroic": "com.heroicgameslauncher.hgl", "heroic-updater": "com.heroicgameslauncher.hgl",
                                "Microsoft Edge": "com.microsoft.edgemac", "Slack": "com.tinyspeck.slackmacgap"]
    private static let nested = ["Google": ["Chrome": "com.google.Chrome"], "BraveSoftware": ["Brave-Browser": "com.brave.Browser"]]
    private static let chromiumCaches: Set<String> = ["Cache", "Code Cache", "GPUCache", "DawnCache", "DawnGraphiteCache", "DawnWebGPUCache", "GraphiteDawnCache",
                                                      "ShaderCache", "GrShaderCache", "CachedData", "CachedExtensionVSIXs"]
    private static let again = "Os pacotes são baixados de novo quando forem necessários."
    private static let tools: [(path: String, title: String, effect: String)] = [
        ("Library/Developer/Xcode/DerivedData", "Xcode: compilações", "A próxima compilação de cada projeto demora mais."),
        ("Library/Caches/Homebrew", "Homebrew", again), (".npm/_cacache", "npm", again), ("Library/Caches/Yarn", "Yarn", again),
        ("Library/Caches/pip", "pip (Python)", again), ("Library/Caches/CocoaPods", "CocoaPods", again), ("Library/Caches/org.swift.swiftpm", "Swift Package Manager", again),
        ("Library/Caches/node-gyp", "node-gyp", again), ("Library/Caches/typescript", "TypeScript", again), ("Library/Caches/electron", "Electron", again),
        (".gradle/caches", "Gradle", again), (".cargo/registry/cache", "Cargo (Rust)", again),
        ("Library/Caches/go-build", "Go: compilações", "A próxima compilação demora mais."),
        (".cache/yt-dlp", "yt-dlp", "Recriado no próximo uso. Vídeos baixados não são afetados."),
        (".cache/mesa_shader_cache", "Mesa: shaders", "Jogos podem engasgar um pouco na primeira vez."),
    ]
    private static func effect(_ id: String) -> String {
        switch id {
        case "com.google.Chrome", "org.mozilla.firefox", "com.brave.Browser", "com.microsoft.edgemac", "com.operasoftware.OperaGX", "com.operasoftware.Opera", "com.vivaldi.Vivaldi", "company.thebrowser.Browser":
            return "Páginas abrem mais devagar na primeira visita. Senhas, histórico e favoritos ficam."
        case "com.spotify.client": return "As músicas são carregadas de novo ao tocar. Downloads offline podem precisar ser refeitos."
        case "com.valvesoftware.steam": return "Imagens da loja e shaders são refeitos. Os jogos instalados ficam."
        default: return "O app recria o que precisar quando for aberto."
        }
    }

    /// "com.empresa.App": três partes ou mais, começando por um domínio.
    private static func looksLikeBundleID(_ n: String) -> Bool {
        let p = n.split(separator: ".")
        return p.count >= 3 && ["com", "org", "net", "io", "app", "ai", "co", "dev", "me", "de", "eu", "br"].contains(p[0].lowercased())
    }

    static func installedApps() -> [AppInfo] {
        let fm = FileManager.default
        var out: [AppInfo] = []
        func visit(_ dir: String, _ depth: Int) {
            for n in (try? fm.contentsOfDirectory(atPath: dir)) ?? [] where !n.hasPrefix(".") {
                let p = dir + "/" + n
                if n.hasSuffix(".app") {
                    if let d = NSDictionary(contentsOfFile: p + "/Contents/Info.plist"), let id = d["CFBundleIdentifier"] as? String {
                        out.append(AppInfo(name: String(n.dropLast(4)), id: id, path: p))
                    }
                } else if depth < 1 { var isDir: ObjCBool = false; if fm.fileExists(atPath: p, isDirectory: &isDir), isDir.boolValue { visit(p, depth + 1) } }
            }
        }
        visit("/Applications", 0); visit(NSHomeDirectory() + "/Applications", 0)
        return out
    }
}

// MARK: - Página

struct SafeCachesView: View {
    @Environment(AppModel.self) private var model
    @State private var chosen: Set<String> = []
    @State private var expanded: Set<String> = []

    var body: some View {
        let safe = model.safeCaches.filter { $0.kind != .leftover }
        let free = safe.filter { !model.isRunning($0.id) }
        let selected = model.safeCaches.filter { chosen.contains($0.id) && !model.isRunning($0.id) }
        VStack(spacing: 0) {
            if model.safeCaches.isEmpty {
                ContentUnavailableView("Nenhum cache seguro por aqui", systemImage: "checkmark.shield",
                                       description: Text("Os caches ficam na sua pasta pessoal. Analise o disco inteiro para encontrá-los."))
            } else {
                HStack(alignment: .center, spacing: 16) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(Fmt.size(safe.reduce(0) { $0 + $1.total })).font(.system(size: 28, weight: .semibold))
                        Text("em cópias temporárias que os apps recriam sozinhos. Documentos, senhas e configurações não entram aqui.")
                            .foregroundStyle(.secondary).lineLimit(2)
                    }
                    Spacer(minLength: 12)
                    let all = !free.isEmpty && free.allSatisfy { chosen.contains($0.id) }
                    Button(all ? "Desmarcar todos" : "Marcar todos (\(Fmt.size(free.reduce(0) { $0 + $1.total })))") {
                        if all { chosen.subtract(free.map(\.id)) } else { chosen.formUnion(free.map(\.id)) }
                    }
                    .controlSize(.large).disabled(free.isEmpty)
                }
                .padding(.horizontal, 20).padding(.vertical, 14)
                Divider()
                List {
                    section("Aplicativos", model.safeCaches.filter { $0.kind == .app })
                    section("Ferramentas de desenvolvimento", model.safeCaches.filter { $0.kind == .tool })
                    section("Sem app correspondente (confira antes)", model.safeCaches.filter { $0.kind == .leftover })
                }
            }
            if !selected.isEmpty { ActionBar(items: selected.flatMap(\.items)) }
        }
        .onChange(of: model.revision) { chosen = [] }
    }

    @ViewBuilder private func section(_ title: String, _ list: [SafeCache]) -> some View {
        if !list.isEmpty {
            SwiftUI.Section(title) {
                ForEach(list) { c in
                    DisclosureGroup(isExpanded: Binding(get: { expanded.contains(c.id) }, set: { if $0 { expanded.insert(c.id) } else { expanded.remove(c.id) } })) {
                        ForEach(c.items) { i in
                            HStack(spacing: 8) {
                                Text(Fmt.short(i.path)).lineLimit(1).truncationMode(.middle).help(i.path)
                                Spacer(minLength: 8)
                                Text(Fmt.size(i.size)).monospacedDigit()
                                RevealButton(item: i)
                            }
                            .font(.callout).foregroundStyle(.secondary)
                            .contextMenu { ItemMenu(items: [i]) { NSWorkspace.shared.open($0.url) } }
                        }
                    } label: { row(c) }
                }
            }
        }
    }

    private func row(_ c: SafeCache) -> some View {
        let running = model.isRunning(c.id)
        return HStack(spacing: 10) {
            Toggle("Selecionar \(c.title)", isOn: Binding(get: { chosen.contains(c.id) && !running }, set: { if $0 { chosen.insert(c.id) } else { chosen.remove(c.id) } }))
                .labelsHidden().toggleStyle(.checkbox).disabled(running)
            Group {
                if let p = c.appPath { Image(nsImage: NSWorkspace.shared.icon(forFile: p)).resizable() }
                else { Image(systemName: c.kind == .tool ? "hammer" : "questionmark.app.dashed").resizable().scaledToFit().foregroundStyle(.secondary).padding(4) }
            }
            .frame(width: 30, height: 30).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(c.title).fontWeight(.medium)
                if running { Label("Aberto agora. Feche o app para poder marcar.", systemImage: "lock").font(.callout).foregroundStyle(.orange) }
                else { Text(c.effect).font(.callout).foregroundStyle(.secondary).lineLimit(2) }
            }
            Spacer(minLength: 12)
            Text(Fmt.size(c.total)).monospacedDigit().foregroundStyle(running ? .secondary : .primary)
        }
        .padding(.vertical, 5)
    }
}
