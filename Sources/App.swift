import SwiftUI
import AppKit

@main
struct RaioXApp: App {
    @State private var model = AppModel()

    var body: some Scene {
        Window("Raio-X Armazenamento", id: "main") {
            RootView().environment(model)
                .frame(minWidth: 860, minHeight: 540)
                .onAppear {
                    // Uso: "Raio-X Armazenamento" --scan /alguma/pasta
                    let a = CommandLine.arguments
                    if let i = a.firstIndex(of: "--scan"), i + 1 < a.count { model.scan(a[i + 1]) }
                }
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in model.refreshHome() }
        }
        .defaultSize(width: 1120, height: 740)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("Analisar pasta…") { model.chooseFolder() }.keyboardShortcut("o").disabled(model.phase == .scanning)
                Button("Analisar de novo") { model.scan(model.scanTarget) }.keyboardShortcut("r").disabled(model.phase != .done)
            }
            CommandMenu("Ir") {
                Button("Voltar") { model.goBack() }.keyboardShortcut("[").disabled(model.back.isEmpty)
                Button("Avançar") { model.goForward() }.keyboardShortcut("]").disabled(model.forward.isEmpty)
                Button("Pasta acima") { model.goUp() }.keyboardShortcut(.upArrow).disabled(model.current?.parent == nil)
            }
        }
    }
}

struct RootView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var m = model
        Group {
            switch model.phase {
            case .home: HomeView()
            case .scanning: ScanningView()
            case .done: ResultView()
            }
        }
        .alert(trashTitle, isPresented: Binding(get: { !m.pendingTrash.isEmpty }, set: { if !$0 { m.pendingTrash = [] } }), presenting: m.pendingTrash.isEmpty ? nil : m.pendingTrash) { _ in
            Button("Mover para o Lixo", role: .destructive) { model.confirmTrash() }
            Button("Cancelar", role: .cancel) { model.pendingTrash = [] }
        } message: { items in
            Text(items.prefix(6).map { "• \($0.name) (\(Fmt.size($0.size)))" }.joined(separator: "\n")
                 + (items.count > 6 ? "\n… e mais \(items.count - 6)" : "")
                 + "\n\nVocê pode recuperar pelo Lixo. O espaço só é liberado quando ele for esvaziado.")
        }
        .alert("Raio-X Armazenamento", isPresented: Binding(get: { m.message != nil }, set: { if !$0 { m.message = nil } })) {
            Button("OK") {}
        } message: { Text(m.message ?? "") }
    }

    private var trashTitle: String {
        let i = model.pendingTrash
        let s = Fmt.size(i.reduce(0) { $0 + max(0, $1.size) })
        return i.count == 1 ? "Mover “\(i[0].name)” para o Lixo?" : "Mover \(i.count) itens (\(s)) para o Lixo?"
    }
}

// MARK: - Início

struct HomeView: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Text("O que você quer analisar?").font(.largeTitle.bold())
                if !model.hasFullAccess {
                    HStack(alignment: .top, spacing: 12) {
                        Image(systemName: "lock.shield").font(.title2).foregroundStyle(.orange)
                        VStack(alignment: .leading, spacing: 6) {
                            Text("Libere o Acesso Total ao Disco para ver tudo").fontWeight(.semibold)
                            Text("Sem ele, dados de apps, iCloud, Google Drive, Mail e Lixo ficam fora da conta. Em Ajustes, ative “Raio-X Armazenamento” na lista (ou adicione com o botão +) e abra o app de novo.")
                                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                            Button("Abrir Ajustes") { model.openFullAccessSettings() }
                        }
                    }
                    .padding(14).frame(maxWidth: .infinity, alignment: .leading)
                    .background(.orange.opacity(0.10), in: RoundedRectangle(cornerRadius: 10))
                }
                ForEach(model.volumes) { v in
                    HStack(spacing: 16) {
                        Image(nsImage: NSWorkspace.shared.icon(forFile: v.path)).resizable().frame(width: 48, height: 48).accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 6) {
                            Text(v.name).font(.title3.weight(.semibold))
                            ProgressView(value: Double(v.used), total: Double(v.total)).tint(.folderFill)
                            Text("\(Fmt.size(v.free)) livres de \(Fmt.size(v.total))").foregroundStyle(.secondary)
                        }
                        Button("Analisar") { model.scan(v.path) }.controlSize(.large)
                            .buttonStyle(.borderedProminent)
                    }
                    .padding(16).background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 10))
                }
                Button { model.chooseFolder() } label: { Label("Analisar só uma pasta…", systemImage: "folder") }.controlSize(.large)
            }
            .padding(32).frame(maxWidth: 720).frame(maxWidth: .infinity)
        }
    }
}

struct ScanningView: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        VStack(spacing: 14) {
            Text(Fmt.size(model.progress.bytes)).font(.system(size: 44, weight: .semibold)).monospacedDigit()
            Text("\(Fmt.count(model.progress.files)) arquivos em \(Fmt.count(model.progress.dirs)) pastas").monospacedDigit().foregroundStyle(.secondary)
            Group {
                if model.scanTotal > 0 { ProgressView(value: min(0.99, Double(model.progress.bytes) / Double(model.scanTotal))) }
                else { ProgressView().progressViewStyle(.linear) }
            }
            .frame(width: 420)
            Text(Fmt.short(model.progress.path)).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle).frame(width: 520)
            if let w = model.waitingOn {
                VStack(spacing: 4) {
                    Label("Esperando o macOS liberar uma pasta", systemImage: "hand.raised").fontWeight(.medium)
                    Text("Se apareceu um pedido de permissão na tela, responda para continuar. Com o Acesso Total ao Disco, isso não acontece.\n\(Fmt.short(w))")
                        .font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
                }
                .padding(12).frame(maxWidth: 480).background(.orange.opacity(0.10), in: RoundedRectangle(cornerRadius: 8))
            }
            Button("Cancelar") { model.cancelScan() }.keyboardShortcut(.cancelAction)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - Resultado

struct ResultView: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        @Bindable var m = model
        NavigationSplitView {
            List(selection: Binding(get: { m.section }, set: { if let s = $0 { m.search = ""; m.section = s } })) {
                ForEach(Section.allCases) { s in Label(s.rawValue, systemImage: s.icon).tag(s) }
            }
            .navigationSplitViewColumnWidth(min: 180, ideal: 200, max: 260)
            .safeAreaInset(edge: .bottom) {
                VStack(alignment: .leading, spacing: 8) {
                    if m.trashedBytes > 0 {
                        Text("\(Fmt.size(m.trashedBytes)) movidos para o Lixo").font(.callout)
                        Button("Abrir o Lixo") { m.openTrash() }
                    }
                    if m.working { ProgressView("Movendo…").controlSize(.small) }
                    Button { m.goHome() } label: { Label("Outro disco ou pasta", systemImage: "chevron.left") }.buttonStyle(.borderless)
                }
                .frame(maxWidth: .infinity, alignment: .leading).padding(14)
            }
        } detail: {
            Group {
                if !m.search.trimmingCharacters(in: .whitespaces).isEmpty { SearchView() }
                else {
                    switch m.section {
                    case .overview: OverviewView()
                    case .map: FoldersView(mapPage: true)
                    case .folders: FoldersView()
                    case .files: FilesView()
                    case .growth: GrowthView()
                    case .forgotten: ForgottenView()
                    case .dups: DuplicatesView()
                    case .caches: SafeCachesView()
                    case .cleanup: CleanupView()
                    }
                }
            }
            .toolbar {
                ToolbarItem { Button { m.scan(m.scanTarget) } label: { Label("Analisar de novo", systemImage: "arrow.clockwise") }.help("Analisar de novo (⌘R)") }
            }
        }
        .searchable(text: $m.search, placement: .toolbar, prompt: "Buscar pastas e arquivos")
        .navigationTitle(m.search.isEmpty ? m.section.rawValue : "Busca")
    }
}

struct OverviewView: View {
    @Environment(AppModel.self) private var model
    @State private var hover: String?

    struct Part: Identifiable { let id: String; let size: Int64; let color: Color; var help: String? }

    var body: some View {
        if let r = model.result {
            let vol = r.isVolume ? model.volume : nil
            let counted = r.cats.reduce(0, +)
            let gap = max(0, (vol?.used ?? 0) - counted)
            let parts = Cat.allCases.map { Part(id: $0.label, size: r.cats[Int($0.rawValue)], color: $0.color) }.filter { $0.size > 0 }
                + (gap > 0 ? [Part(id: "Não identificado", size: gap, color: .hidden, help: "Memória virtual, snapshots do Time Machine e pastas que o macOS não deixou ler")] : [])
            let total = max(1, vol?.total ?? counted)
            ScrollView {
                VStack(alignment: .leading, spacing: 26) {
                    VStack(alignment: .leading, spacing: 4) {
                        if let vol {
                            Text("\(Fmt.size(vol.free)) livres").font(.system(size: 34, weight: .semibold))
                            Text("de \(Fmt.size(vol.total)) em \(vol.name)" + (vol.purgeable > 1_000_000_000 ? ". O macOS pode liberar mais \(Fmt.size(vol.purgeable)) sozinho, se precisar." : ""))
                                .foregroundStyle(.secondary)
                        } else {
                            Text(Fmt.size(r.root.size)).font(.system(size: 34, weight: .semibold))
                            Text("em \(Fmt.short(r.root.path))").foregroundStyle(.secondary)
                        }
                        Text("\(Fmt.count(Int(r.root.files))) arquivos analisados em \(r.duration.formatted(.number.precision(.fractionLength(1)))) s"
                             + (r.denied > 0 ? " · \(Fmt.count(r.denied)) pastas sem acesso" : ""))
                            .font(.callout).foregroundStyle(.secondary)
                    }
                    VStack(alignment: .leading, spacing: 14) {
                        GeometryReader { g in
                            HStack(spacing: 2) {
                                ForEach(parts) { p in
                                    let w = (g.size.width - CGFloat(parts.count * 2)) * Double(p.size) / Double(max(total, counted))
                                    if w >= 1 {
                                        Rectangle().fill(p.color).frame(width: w).opacity(hover == nil || hover == p.id ? 1 : 0.35)
                                            .onHover { hover = $0 ? p.id : nil }.help("\(p.id): \(Fmt.size(p.size))")
                                    }
                                }
                                if vol != nil { Rectangle().fill(.quaternary).help("Livre") } else { Spacer(minLength: 0) }
                            }
                            .clipShape(RoundedRectangle(cornerRadius: 6))
                        }
                        .frame(height: 26).accessibilityHidden(true)
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 215), spacing: 18, alignment: .leading)], alignment: .leading, spacing: 8) {
                            ForEach(parts) { p in
                                HStack(spacing: 7) {
                                    RoundedRectangle(cornerRadius: 2.5).fill(p.color).frame(width: 11, height: 11)
                                    Text(p.id).lineLimit(1)
                                    Spacer(minLength: 4)
                                    Text(Fmt.size(p.size)).monospacedDigit().foregroundStyle(.secondary)
                                }
                                .contentShape(Rectangle()).onHover { hover = $0 ? p.id : nil }
                                .help(p.help ?? "\(Fmt.pct(p.size, total)) do total")
                            }
                        }
                    }
                    ViewThatFits(in: .horizontal) {
                        HStack(alignment: .top, spacing: 28) { hotspots(r).frame(minWidth: 330); biggest(r).frame(minWidth: 330) }
                        VStack(alignment: .leading, spacing: 26) { hotspots(r); biggest(r) }
                    }
                    let safe = model.groups.filter { !$0.caution }.reduce(0) { $0 + $1.total }
                    if safe > 0 {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("\(Fmt.size(safe)) em caches, instaladores, registros e Lixo").fontWeight(.semibold)
                                Text("Revise a lista e escolha o que sai.").foregroundStyle(.secondary)
                            }
                            Spacer()
                            if !model.safeCaches.isEmpty { Button("Ver caches seguros") { model.section = .caches }.controlSize(.large) }
                            Button("Revisar limpeza") { model.section = .cleanup }.controlSize(.large)
                        }
                        .padding(16).background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 10))
                    }
                }
                .padding(24).frame(maxWidth: 1100, alignment: .leading).frame(maxWidth: .infinity)
            }
            .id(model.revision)
        }
    }

    private func hotspots(_ r: ScanResult) -> some View {
        rows("Pastas que mais ocupam", AppModel.hotspots(r).map { Item($0) }, all: nil)
    }
    private func biggest(_ r: ScanResult) -> some View {
        rows("Maiores arquivos", r.bigFiles.prefix(8).map { Item($0) }, all: .files)
    }
    private func rows(_ title: String, _ items: [Item], all: Section?) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title).font(.headline)
                Spacer()
                if let all { Button("Ver todos") { model.section = all }.buttonStyle(.link) }
            }
            .padding(.bottom, 4)
            ForEach(items) { i in
                HStack(spacing: 8) {
                    Button { if i.isDir { model.open(path: i.path) } else { model.reveal([i]) } } label: {
                        HStack { NameCell(item: i, showPath: true); Spacer(minLength: 8); Text(Fmt.size(i.size)).monospacedDigit() }
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    RevealButton(item: i)
                }
                .padding(.vertical, 4)
                .contextMenu { ItemMenu(items: [i]) { NSWorkspace.shared.open($0.url) } }
            }
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }
}

struct FoldersView: View {
    @Environment(AppModel.self) fileprivate var model
    var mapPage = false      // página Mapa: vários níveis de uma vez
    @AppStorage("asMap") private var asMap = false
    @State private var items: [Item] = []
    @State private var hidden = 0
    @State private var selection: Set<String> = []
    @State private var loadedPath = ""

    var body: some View {
        if let d = model.current {
            let path = d.path
            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    ControlGroup {
                        Button { model.goBack() } label: { Image(systemName: "chevron.left") }.disabled(model.back.isEmpty).help("Voltar (⌘[)").accessibilityLabel("Voltar")
                        Button { model.goForward() } label: { Image(systemName: "chevron.right") }.disabled(model.forward.isEmpty).help("Avançar (⌘])").accessibilityLabel("Avançar")
                    }
                    .fixedSize()
                    ViewThatFits(in: .horizontal) {
                        crumbs(d).frame(maxWidth: .infinity, alignment: .leading)
                        ScrollView(.horizontal, showsIndicators: false) { crumbs(d) }.defaultScrollAnchor(.trailing)
                    }
                    Text(Fmt.size(d.size)).monospacedDigit().fontWeight(.medium)
                    Button { model.reveal([Item(d)]) } label: { Label("Finder", systemImage: "arrow.up.forward.app") }.help("Mostrar esta pasta no Finder")
                    if !mapPage {
                        Picker("Modo", selection: $asMap) {
                            Image(systemName: "list.bullet").tag(false).accessibilityLabel("Lista")
                            Image(systemName: "square.grid.2x2").tag(true).accessibilityLabel("Mapa")
                        }
                        .pickerStyle(.segmented).labelsHidden().fixedSize().help("Lista ou mapa")
                    }
                }
                .padding(.horizontal, 14).padding(.vertical, 9)
                Divider()
                if loadedPath == path && items.isEmpty {
                    ContentUnavailableView(d.denied ? "Sem acesso a esta pasta" : d.cloudOnly ? "Esta pasta está só na nuvem" : "Pasta vazia",
                                           systemImage: d.denied ? "lock" : d.cloudOnly ? "icloud" : "folder",
                                           description: Text(d.denied ? "Libere o Acesso Total ao Disco nos Ajustes do macOS." : d.cloudOnly ? "Ela não ocupa espaço no Mac." : ""))
                } else if mapPage {
                    TreeMap(items: items, total: d.size, levels: 4, selection: $selection)
                } else if asMap { TreeMap(items: items, total: d.size, selection: $selection) }
                else { ItemTable(items: items, total: d.size, selection: $selection) }
                if hidden > 0 && !mapPage {
                    Text("Mostrando os \(Fmt.count(AppModel.folderLimit)) maiores. Há mais \(Fmt.count(hidden)) itens menores nesta pasta.")
                        .font(.caption).foregroundStyle(.secondary).padding(6)
                }
            }
            .task(id: "\(path)#\(model.revision)") {
                if loadedPath != path { selection = [] }
                let (i, h) = await model.loadItems(of: d)
                if !Task.isCancelled { items = i; hidden = h; loadedPath = path }
            }
        }
    }
}

extension FoldersView {
    fileprivate func crumbs(_ d: Dir) -> some View {
        HStack(spacing: 3) {
            ForEach(Array(d.chain.enumerated()), id: \.offset) { n, x in
                if n > 0 { Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.tertiary) }
                Button(n == 0 ? Fmt.rootName(x.name) : x.name) { model.open(x) }
                    .buttonStyle(.borderless).foregroundStyle(x === d ? .primary : .secondary).fontWeight(x === d ? .semibold : .regular).fixedSize()
            }
        }
    }
}

struct FilesView: View {
    @Environment(AppModel.self) private var model
    @State private var cat: Cat?
    @State private var minMB = 50
    @State private var months = 0
    @State private var items: [Item] = []
    @State private var matches = 0
    @State private var sum: Int64 = 0
    @State private var selection: Set<String> = []

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 14) {
                Picker("Tipo", selection: $cat) {
                    Text("Todos").tag(Cat?.none)
                    ForEach(Cat.allCases) { Text($0.label).tag(Cat?.some($0)) }
                }
                Picker("Tamanho", selection: $minMB) {
                    Text("1 MB ou mais").tag(1); Text("50 MB ou mais").tag(50); Text("100 MB ou mais").tag(100)
                    Text("500 MB ou mais").tag(500); Text("1 GB ou mais").tag(1000); Text("5 GB ou mais").tag(5000)
                }
                Picker("Modificado", selection: $months) {
                    Text("Qualquer data").tag(0); Text("Há mais de 6 meses").tag(6); Text("Há mais de 1 ano").tag(12); Text("Há mais de 2 anos").tag(24)
                }
                Spacer(minLength: 0)
            }
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 14).padding(.vertical, 9)
            Divider()
            ItemTable(items: items, showPath: true, selection: $selection)
            Text("\(Fmt.count(matches)) arquivos, \(Fmt.size(sum))" + (matches > AppModel.filesLimit ? ". Mostrando os \(Fmt.count(AppModel.filesLimit)) maiores." : ""))
                .font(.caption).foregroundStyle(.secondary).padding(6)
        }
        .task(id: "\(cat?.rawValue ?? 99)-\(minMB)-\(months)-\(model.revision)") {
            guard let r = model.result else { return }
            let (c, mb, mo) = (cat, Int64(minMB) * 1_000_000, months)
            let out = await Task.detached(priority: .userInitiated) { AppModel.filterFiles(r, cat: c, minBytes: mb, months: mo) }.value
            if !Task.isCancelled { (items, matches, sum) = out }
        }
    }
}

struct SearchView: View {
    @Environment(AppModel.self) private var model
    @State private var items: [Item] = []
    @State private var done = ""
    @State private var selection: Set<String> = []

    var body: some View {
        let q = model.search.trimmingCharacters(in: .whitespaces)
        VStack(spacing: 0) {
            if done == q && items.isEmpty { ContentUnavailableView.search(text: q) }
            else { ItemTable(items: items, showPath: true, selection: $selection) }
            Text("A busca cobre todas as pastas e os arquivos de 1 MB ou mais.").font(.caption).foregroundStyle(.secondary).padding(6)
        }
        .task(id: "\(q)#\(model.revision)") {
            try? await Task.sleep(for: .milliseconds(200))
            guard !Task.isCancelled, let r = model.result else { return }
            let work = Task.detached(priority: .userInitiated) { AppModel.searchAll(r, q) }
            let out = await withTaskCancellationHandler { await work.value } onCancel: { work.cancel() }
            if !Task.isCancelled { items = out; done = q }
        }
    }
}

struct CleanupView: View {
    @Environment(AppModel.self) private var model
    @State private var chosen: Set<String> = []
    @State private var expanded: Set<String> = []
    private static let limit = 100

    var body: some View {
        let selected = model.groups.flatMap(\.items).filter { chosen.contains($0.id) }
        VStack(spacing: 0) {
            if model.groups.isEmpty {
                ContentUnavailableView("Nada para limpar aqui", systemImage: "sparkles", description: Text("A Limpeza procura caches, instaladores e afins na sua pasta pessoal. Analise o disco inteiro para ver tudo."))
            } else {
                List {
                    ForEach(model.groups) { g in
                        DisclosureGroup(isExpanded: Binding(get: { expanded.contains(g.id) }, set: { if $0 { expanded.insert(g.id) } else { expanded.remove(g.id) } })) {
                            ForEach(g.items.prefix(Self.limit)) { i in row(i, selectable: g.id != "trash") }
                            if g.items.count > Self.limit {
                                Text("Mais \(Fmt.count(g.items.count - Self.limit)) itens menores. Marcar o grupo inclui todos.").font(.caption).foregroundStyle(.secondary)
                            }
                        } label: { header(g) }
                    }
                }
            }
            if !selected.isEmpty { ActionBar(items: selected) }
        }
        .onChange(of: model.revision) { chosen = [] }
    }

    private func header(_ g: CleanGroup) -> some View {
        HStack(spacing: 12) {
            if g.id != "trash" {
                let ids = Set(g.items.map(\.id))
                Toggle("Selecionar \(g.title)", isOn: Binding(get: { ids.isSubset(of: chosen) }, set: { if $0 { chosen.formUnion(ids) } else { chosen.subtract(ids) } }))
                    .labelsHidden().toggleStyle(.checkbox)
            }
            Image(systemName: g.icon).font(.title3).frame(width: 26).foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 8) {
                    Text(g.title).fontWeight(.semibold)
                    if g.caution { Label("Revise antes", systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.orange) }
                }
                Text(g.detail).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 12)
            if g.id == "trash" { Button("Abrir o Lixo") { model.openTrash() } }
            Text(Fmt.size(g.total)).font(.title3).monospacedDigit()
        }
        .padding(.vertical, 8)
    }

    private func row(_ i: Item, selectable: Bool) -> some View {
        HStack(spacing: 8) {
            if selectable {
                Toggle("Selecionar \(i.name)", isOn: Binding(get: { chosen.contains(i.id) }, set: { if $0 { chosen.insert(i.id) } else { chosen.remove(i.id) } }))
                    .labelsHidden().toggleStyle(.checkbox)
            }
            NameCell(item: i, showPath: true)
            Spacer(minLength: 8)
            Text(Fmt.size(i.size)).monospacedDigit().foregroundStyle(.secondary)
            RevealButton(item: i)
        }
        .contextMenu { ItemMenu(items: [i]) { NSWorkspace.shared.open($0.url) } }
    }
}
