import SwiftUI
import AppKit
import QuickLook

@MainActor @Observable
final class DupModel {
    enum Phase { case idle, running, done }
    private(set) var phase = Phase.idle
    private(set) var progress = DupScanner.Progress()
    private(set) var groups: [DupGroup] = []
    private(set) var partial = false
    private(set) var checking = false
    var chosen: Set<String> = []
    private(set) var ignored: [String]
    @ObservationIgnored var home = NSHomeDirectory()
    @ObservationIgnored private var scanner: DupScanner?
    @ObservationIgnored private var ticker: Timer?

    init() {
        ignored = UserDefaults.standard.stringArray(forKey: "dupIgnored") ?? []
    }

    func start(_ r: ScanResult) {
        reset()
        let s = DupScanner(result: r, ignored: ignored, home: home)
        scanner = s; phase = .running; progress = .init()
        ticker = Timer.scheduledTimer(withTimeInterval: 0.2, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.progress = s.snapshot() } }
        Task.detached(priority: .utility) {
            let g = s.run()
            await MainActor.run {
                guard self.scanner === s else { return }
                self.ticker?.invalidate(); self.ticker = nil; self.scanner = nil
                self.groups = g ?? []; self.phase = g == nil ? .idle : .done
            }
        }
    }
    func stop() { partial = true; scanner?.stop() }
    func reset() {
        scanner?.cancel(); scanner = nil; ticker?.invalidate(); ticker = nil
        phase = .idle; groups = []; chosen = []; partial = false; checking = false
    }

    // Marcação: sempre sobra pelo menos uma cópia por grupo
    func canChoose(_ c: DupCopy, in g: DupGroup) -> Bool {
        c.removable && (chosen.contains(c.id) || g.copies.filter { !chosen.contains($0.id) }.count > 1)
    }
    func set(_ c: DupCopy, in g: DupGroup, _ on: Bool) {
        if on { if canChoose(c, in: g) { chosen.insert(c.id) } } else { chosen.remove(c.id) }
    }
    func suggest(_ list: [DupGroup]) { for g in list { chosen.subtract(g.copies.map(\.id)); chosen.formUnion(g.suggested.map(\.id)) } }

    /// Espaço que volta ao marcar: um clone só libera quando todos os que dividem o espaço com ele saem.
    func frees(_ list: [DupGroup]) -> Int64 {
        list.reduce(0) { sum, g in
            let gone = Set(g.copies.filter { chosen.contains($0.id) }.map(\.cloneKey)), kept = Set(g.copies.filter { !chosen.contains($0.id) }.map(\.cloneKey))
            return sum + Int64(gone.subtracting(kept).count) * g.size
        }
    }

    // Pastas ignoradas
    func ignore(_ p: String) { if !ignored.contains(p) { ignored.append(p); saveIgnored() }; filter { !DupScanner.isIgnored($0.id, self.ignored) } }
    func unignore(_ p: String) { ignored.removeAll { $0 == p }; saveIgnored() }
    private func saveIgnored() { UserDefaults.standard.set(ignored, forKey: "dupIgnored") }

    /// Tira da lista o que já foi para o Lixo.
    func removed(_ paths: [String]) { if phase == .done { filter { !DupScanner.isIgnored($0.id, paths) } } }
    private func filter(_ keep: (DupCopy) -> Bool) {
        groups = groups.compactMap { g in
            var g = g; g.copies = g.copies.filter(keep)
            return g.copies.count > 1 ? g : nil
        }
        chosen.formIntersection(groups.flatMap(\.copies).map(\.id))
        for g in groups where g.copies.allSatisfy({ chosen.contains($0.id) }) { chosen.remove(g.keep.id) }
    }

    /// Antes de mandar para o Lixo, confere que as marcadas e pelo menos uma das que ficam continuam iguais ao que foi comparado.
    func trash(_ list: [DupGroup], _ model: AppModel) {
        let picked = chosen
        checking = true
        Task.detached(priority: .userInitiated) {
            var good: [Item] = [], changed: [String] = []
            for g in list {
                let out = g.copies.filter { picked.contains($0.id) && $0.removable }
                guard !out.isEmpty else { continue }
                let stays = g.copies.contains { !picked.contains($0.id) && DupScanner.unchanged($0) }
                if stays && out.allSatisfy(DupScanner.unchanged) { good += out.map(\.item) } else { changed.append(g.copies[0].item.name) }
            }
            await MainActor.run { [good, changed] in
                self.checking = false
                if changed.isEmpty { model.askTrash(good) }
                else { model.message = "Nada foi movido. Mudou desde a comparação: " + changed.prefix(3).map { "“\($0)”" }.joined(separator: ", ") + (changed.count > 3 ? " e mais \(changed.count - 3)" : "") + ". Procure duplicados de novo." }
            }
        }
    }
}

struct DuplicatesView: View {
    @Environment(AppModel.self) private var model
    @AppStorage("dupMinMB") private var minMB = 10
    @AppStorage("dupKind") private var kind = DupGroup.Kind.mine
    @State private var preview: URL?
    private static let limit = 200

    var body: some View {
        let d = model.dups
        switch d.phase {
        case .idle: intro
        case .running: running(d)
        case .done: results(d)
        }
    }

    private var intro: some View {
        VStack(spacing: 14) {
            Image(systemName: "square.on.square").font(.system(size: 44)).foregroundStyle(.secondary).accessibilityHidden(true)
            Text("Encontrar arquivos e pastas repetidos").font(.title2.weight(.semibold))
            Text("A comparação é feita pelo conteúdo inteiro, não pelo nome, em arquivos de 1 MB ou mais. Costuma levar de segundos a alguns minutos. Você pode usar as outras páginas enquanto isso.")
                .foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: 460)
            Button("Procurar duplicados") { if let r = model.result { model.dups.start(r) } }.controlSize(.large).buttonStyle(.borderedProminent)
            ignoredMenu.fixedSize()
        }
        .padding(24).frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func running(_ d: DupModel) -> some View {
        VStack(spacing: 12) {
            Text(d.progress.phase).font(.title2.weight(.semibold))
            Group {
                if d.progress.total > 0 { ProgressView(value: min(1, Double(d.progress.done) / Double(d.progress.total))) }
                else { ProgressView().progressViewStyle(.linear) }
            }
            .frame(width: 420)
            if d.progress.phase == "Comparando conteúdo" {
                Text("\(Fmt.size(d.progress.done)) de \(Fmt.size(d.progress.total)) lidos").monospacedDigit().foregroundStyle(.secondary)
                Text(d.progress.found == 0 ? "Nada repetido até agora" : "\(Fmt.count(d.progress.found)) repetidos até agora, \(Fmt.size(d.progress.reclaim)) em cópias").monospacedDigit()
            }
            Text(d.progress.path.isEmpty ? " " : Fmt.short(d.progress.path)).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle).frame(width: 520)
            HStack {
                Button("Cancelar") { d.reset() }
                Button("Parar e ver o que já achou") { d.stop() }.disabled(d.partial || d.progress.found == 0)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func results(_ d: DupModel) -> some View {
        let big = d.groups.filter { $0.size >= Int64(minMB) * 1_000_000 }
        let byKind = Dictionary(grouping: big, by: \.kind)
        let list = byKind[kind] ?? []
        let shown = Array(list.prefix(Self.limit))
        let picked = shown.flatMap { g in g.copies.filter { d.chosen.contains($0.id) } }
        let hints = shown.reduce(0) { $0 + $1.suggested.count }
        return VStack(spacing: 0) {
            HStack(spacing: 16) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(Fmt.size(list.reduce(0) { $0 + $1.reclaimable })).font(.system(size: 28, weight: .semibold))
                    Text("em \(Fmt.count(list.count)) grupos de cópias idênticas, deixando uma de cada." + (d.partial ? " Busca interrompida: pode haver mais." : ""))
                        .foregroundStyle(.secondary).lineLimit(2)
                }
                Spacer(minLength: 12)
                Button("Marcar sugestões") { d.suggest(shown) }.controlSize(.large).disabled(hints == 0)
                    .help("Em cada grupo, deixa a cópia mais antiga e marca as outras")
                    .opacity(kind == .mine ? 1 : 0).accessibilityHidden(kind != .mine)
            }
            .padding(.horizontal, 20).padding(.top, 14).padding(.bottom, 8)
            Picker("Mostrar", selection: $kind) {
                ForEach(DupGroup.Kind.allCases) { k in Text("\(k.rawValue) (\(Fmt.count(byKind[k]?.count ?? 0)))").tag(k) }
            }
            .pickerStyle(.segmented).labelsHidden().padding(.horizontal, 20).padding(.bottom, 8)
            HStack(spacing: 14) {
                Picker("Tamanho", selection: $minMB) { Text("1 MB ou mais").tag(1); Text("10 MB ou mais").tag(10); Text("100 MB ou mais").tag(100); Text("1 GB ou mais").tag(1000) }.fixedSize()
                Spacer(minLength: 0)
                ignoredMenu.fixedSize()
                Button { if let r = model.result { d.start(r) } } label: { Image(systemName: "arrow.clockwise") }.help("Procurar de novo").accessibilityLabel("Procurar de novo")
            }
            .controlSize(.small).padding(.horizontal, 20).padding(.bottom, 10)
            if kind != .mine {
                Label(kind == .backup ? "Aqui a outra cópia está na nuvem ou em uma pasta de backup, provavelmente de propósito. O app não sugere nada."
                                      : "Programas, jogos e projetos costumam precisar da própria cópia. O app não sugere nada, e o que um app guarda para si fica travado.", systemImage: "info.circle")
                    .font(.callout).foregroundStyle(.secondary).lineLimit(2).frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 20).padding(.bottom, 10)
            }
            Divider()
            if shown.isEmpty {
                ContentUnavailableView("Nada repetido aqui", systemImage: "checkmark.circle",
                                       description: Text("Nenhum repetido deste tipo com esse tamanho."))
            } else {
                List {
                    ForEach(shown) { g in
                        SwiftUI.Section { ForEach(g.copies) { row($0, g, d) } } header: { header(g) }
                    }
                    if list.count > shown.count { Text("Mostrando os \(Self.limit) grupos que mais liberam espaço, de \(Fmt.count(list.count)).").font(.caption).foregroundStyle(.secondary) }
                }
            }
            if !picked.isEmpty {
                ActionBar(items: picked.map(\.item), detail: "Libera \(Fmt.size(d.frees(shown))) ao esvaziar o Lixo", busy: d.checking) { d.trash(shown, model) }
            }
        }
        .quickLookPreview($preview)
    }

    private func header(_ g: DupGroup) -> some View {
        HStack(spacing: 8) {
            Image(nsImage: Icons.icon(g.keep.item)).resizable().frame(width: 20, height: 20).accessibilityHidden(true)
            Text(g.keep.item.name).font(.body.weight(.semibold)).foregroundStyle(.primary).lineLimit(1).truncationMode(.middle)
            Text("\(g.copies.count) cópias de \(Fmt.size(g.size))" + (g.isFolder ? ", pasta inteira" : "")).font(.callout).foregroundStyle(.secondary).fixedSize()
            Spacer(minLength: 8)
            Text(g.reclaimable > 0 ? "até \(Fmt.size(g.reclaimable))" : "não libera espaço").font(.callout.weight(.medium)).monospacedDigit().foregroundStyle(g.reclaimable > 0 ? .primary : .secondary).fixedSize()
        }
        .padding(.vertical, 4)
    }

    private func row(_ c: DupCopy, _ g: DupGroup, _ d: DupModel) -> some View {
        let can = d.canChoose(c, in: g)
        return HStack(spacing: 9) {
            Toggle("Marcar \(c.item.path)", isOn: Binding(get: { d.chosen.contains(c.id) }, set: { d.set(c, in: g, $0) }))
                .labelsHidden().toggleStyle(.checkbox).disabled(!can)
                .help(can || !c.removable ? "" : "Pelo menos uma cópia precisa ficar")
            VStack(alignment: .leading, spacing: 1) {
                Text(Fmt.short(c.item.folder) + "/" + c.item.name).lineLimit(1).truncationMode(.middle)
                note(c, g, last: !can && c.removable)
            }
            .help(c.item.path)
            Spacer(minLength: 10)
            Text(c.item.date.formatted(date: .numeric, time: .omitted)).monospacedDigit().foregroundStyle(.secondary)
            RevealButton(item: c.item)
        }
        .padding(.vertical, 2)
        .contextMenu {
            Button("Mostrar no Finder") { model.reveal([c.item]) }
            Button("Visualização rápida") { preview = c.item.url }
            Button("Copiar caminho") { model.copyPaths([c.item]) }
            Divider()
            Button("Ignorar a pasta “\((c.item.folder as NSString).lastPathComponent)”") { d.ignore(c.item.folder) }
        }
    }

    @ViewBuilder private func note(_ c: DupCopy, _ g: DupGroup, last: Bool) -> some View {
        Group {
            if last { Label("Esta fica: é a última cópia", systemImage: "checkmark.shield") }
            else if c.locked { Label("Faz parte de uma pasta repetida ou protegida", systemImage: "lock") }
            else if c.place == .cloud { Label("Sincronizado: apagar aqui apaga na nuvem e nos outros aparelhos", systemImage: "icloud").foregroundStyle(.orange) }
            else if c.place == .app { Label("Guardado por um app: só dá para remover pelo próprio app", systemImage: "lock") }
            else if c.place == .program { Label("Parte de programa, jogo ou projeto: apagar pode quebrar", systemImage: "exclamationmark.triangle").foregroundStyle(.orange) }
            else if c.place == .backup { Label("Em uma pasta de backup", systemImage: "archivebox") }
            else if c.place == .installed { Label("Aplicativo instalado", systemImage: "app") }
            else if g.isClone(c) { Label("Divide o espaço com outra cópia: apagar só esta não libera nada", systemImage: "link") }
        }
        .font(.caption).foregroundStyle(.secondary).lineLimit(1)
    }

    private var ignoredMenu: some View {
        let d = model.dups
        return Menu("Pastas ignoradas (\(d.ignored.count))") {
            ForEach(d.ignored, id: \.self) { p in Button("Voltar a incluir \(Fmt.short(p))") { d.unignore(p) } }
            if !d.ignored.isEmpty { Divider() }
            Button("Ignorar outra pasta…") {
                let p = NSOpenPanel(); p.canChooseDirectories = true; p.canChooseFiles = false; p.prompt = "Ignorar"
                if p.runModal() == .OK, let u = p.url { d.ignore(u.path) }
            }
        }
    }
}
