import SwiftUI
import AppKit
import QuickLook

// MARK: - Cores (paleta validada para daltonismo, com passos próprios para claro e escuro)

extension Color {
    init(light: UInt32, dark: UInt32) {
        func c(_ h: UInt32) -> NSColor {
            NSColor(srgbRed: CGFloat(h >> 16 & 255) / 255, green: CGFloat(h >> 8 & 255) / 255, blue: CGFloat(h & 255) / 255, alpha: 1)
        }
        self.init(nsColor: NSColor(name: nil) { $0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? c(dark) : c(light) })
    }
    static let folderFill = Color(light: 0x2370cd, dark: 0x2370cd)
    static let hidden = Color(light: 0x8f959e, dark: 0x6b7078)
}

extension Cat {
    var label: String {
        switch self {
        case .video: "Vídeos"; case .image: "Imagens"; case .audio: "Áudio"; case .docs: "Documentos"
        case .apps: "Aplicativos"; case .dev: "Desenvolvimento"; case .appData: "Dados de apps"
        case .archive: "Compactados e discos"; case .system: "Sistema"; case .other: "Outros"
        }
    }
    /// (claro, escuro)
    var hex: (UInt32, UInt32) {
        switch self {
        case .video: (0x257de0, 0x338ced)
        case .image: (0xf47230, 0xe76624)
        case .audio: (0x00b894, 0x00a888)
        case .docs: (0xf2a600, 0xd28e05)
        case .apps: (0xee7fac, 0xe24d8b)
        case .dev: (0x008a17, 0x0aac23)
        case .appData: (0x6a4ce2, 0x9887ef)
        case .archive: (0xec4647, 0xeb6263)
        case .system: (0x5b616b, 0x8d939c)
        case .other: (0xb4b9c1, 0x5a5f68)
        }
    }
    var color: Color { Color(light: hex.0, dark: hex.1) }

    /// As 8 cores de identidade, na ordem fixa que funciona para daltônicos.
    static let hues: [Cat] = [.video, .image, .audio, .docs, .apps, .dev, .appData, .archive]
}

// MARK: - Cores do mapa

enum MapColors: String, CaseIterable, Identifiable {
    case folder = "Por pasta", type = "Por tipo de arquivo", blue = "Só azul"
    var id: String { rawValue }
}

struct RGB {
    var r: Double, g: Double, b: Double
    init(_ h: UInt32) { r = Double(h >> 16 & 255) / 255; g = Double(h >> 8 & 255) / 255; b = Double(h & 255) / 255 }
    func mixed(_ o: RGB, _ t: Double) -> RGB { var c = self; c.r += (o.r - r) * t; c.g += (o.g - g) * t; c.b += (o.b - b) * t; return c }
    var color: Color { Color(.sRGB, red: r, green: g, blue: b) }
    /// Branco quando dá para ler bem; senão, preto.
    var ink: Color {
        func l(_ v: Double) -> Double { v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
        let lum = 0.2126 * l(r) + 0.7152 * l(g) + 0.0722 * l(b)
        return 1.05 / (lum + 0.05) >= 3.7 ? .white : Color(.sRGB, red: 0.04, green: 0.04, blue: 0.04)
    }
}

enum Paint: Hashable {
    case hue(Int)      // uma das 8 cores, por pasta
    case cat(Cat)      // cor do tipo de arquivo
    case gray          // pastas menores, sem cor própria
    case frame         // moldura neutra em volta de itens coloridos
    case blue

    func rgb(shade: Int, isFile: Bool, dark: Bool) -> RGB {
        func pick(_ h: (UInt32, UInt32)) -> RGB { RGB(dark ? h.1 : h.0) }
        func deeper(_ c: RGB) -> RGB { c.mixed(RGB(0), min(0.45, Double(shade) * 0.16)) }
        switch self {
        case .hue(let i): let c = pick(Cat.hues[i].hex); return isFile ? c.mixed(RGB(0xffffff), dark ? 0.32 : 0.45) : deeper(c)
        case .cat(let c): return pick(c.hex)
        case .gray: let c = pick((0x8f959e, 0x6b7078)); return isFile ? c.mixed(RGB(dark ? 0x191919 : 0xffffff), 0.4) : deeper(c)
        case .frame: return dark ? RGB(0x2e3136).mixed(RGB(0xffffff), Double(shade) * 0.05) : RGB(0xe6e8ec).mixed(RGB(0), Double(shade) * 0.05)
        case .blue: return isFile ? pick((0xd6d9de, 0x3d4046)) : RGB([0x257de0, 0x1b64be, 0x0f4a96, 0x0e3d7e][min(shade, 3)])
        }
    }
}

// MARK: - Menu de contexto e barra de ações, iguais em todas as telas

struct ItemMenu: View {
    @Environment(AppModel.self) private var model
    let items: [Item]
    var preview: (Item) -> Void

    var body: some View {
        if let first = items.first {
            Button("Mostrar no Finder") { model.reveal(items) }
            if items.count == 1 {
                if first.isDir { Button("Ver conteúdo aqui") { model.open(path: first.path) } }
                else { Button("Ver pasta deste arquivo aqui") { model.open(path: first.folder) } }
                Button("Abrir") { NSWorkspace.shared.open(first.url) }
                Button("Visualização rápida") { preview(first) }
            }
            Button("Copiar caminho") { model.copyPaths(items) }
            Divider()
            Button("Mover para o Lixo…") { model.askTrash(items) }
        }
    }
}

struct ActionBar: View {
    @Environment(AppModel.self) private var model
    let items: [Item]
    var detail: String?
    var busy = false
    var trash: (() -> Void)?                 // quando a página confere algo antes
    var preview: ((Item) -> Void)?

    init(items: [Item], detail: String? = nil, busy: Bool = false, trash: @escaping () -> Void) {
        self.items = items; self.detail = detail; self.busy = busy; self.trash = trash
    }
    init(items: [Item], preview: ((Item) -> Void)? = nil) { self.items = items; self.preview = preview }

    var body: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 1) {
                Text(items.count == 1 ? items[0].name : "\(Fmt.count(items.count)) itens selecionados").fontWeight(.medium)
                Text(detail ?? (items.count == 1 ? Fmt.short(items[0].path) : Fmt.size(items.reduce(0) { $0 + max(0, $1.size) })))
                    .font(.caption).foregroundStyle(.secondary)
            }
            .lineLimit(1).truncationMode(.middle)
            Spacer(minLength: 12)
            if items.count == 1, let preview {
                Button { preview(items[0]) } label: { Label("Visualizar", systemImage: "eye") }
            }
            Button { if let trash { trash() } else { model.askTrash(items) } } label: { Label(busy ? "Conferindo…" : "Mover para o Lixo…", systemImage: "trash") }.disabled(busy)
            Button { model.reveal(items) } label: { Label("Mostrar no Finder", systemImage: "arrow.up.forward.app") }
                .buttonStyle(.borderedProminent)
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(.horizontal, 16).padding(.vertical, 10)
        .background(.bar)
        .overlay(alignment: .top) { Divider() }
    }
}

struct NameCell: View {
    let item: Item
    var showPath = false
    var body: some View {
        HStack(spacing: 7) {
            Image(nsImage: Icons.icon(item)).resizable().frame(width: 18, height: 18).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 6) {
                    Text(item.name).lineLimit(1).truncationMode(.middle)
                    if let n = item.note { Text(n).font(.caption).foregroundStyle(.secondary) }
                }
                if showPath { Text(Fmt.short(item.folder)).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle) }
            }
        }
        .help(item.path)
    }
}

struct RevealButton: View {
    @Environment(AppModel.self) private var model
    let item: Item
    var body: some View {
        Button { model.reveal([item]) } label: { Image(systemName: "arrow.up.forward.app") }
            .buttonStyle(.borderless).help("Mostrar no Finder").accessibilityLabel("Mostrar \(item.name) no Finder")
    }
}

// MARK: - Tabela

struct ItemTable: View {
    @Environment(AppModel.self) private var model
    let items: [Item]
    var showPath = false
    var total: Int64 = 0
    var dateTitle = "Modificado"
    @Binding var selection: Set<String>
    @State private var order = [KeyPathComparator(\Item.size, order: .reverse)]
    @State private var sorted: [Item] = []
    @State private var preview: URL?

    private var selected: [Item] { selection.isEmpty ? [] : sorted.filter { selection.contains($0.id) } }

    var body: some View {
        VStack(spacing: 0) {
            Table(sorted, selection: $selection, sortOrder: $order) {
                TableColumn("Nome", value: \.name) { NameCell(item: $0, showPath: showPath) }
                    .width(min: 200, ideal: 380)
                TableColumn("Tamanho", value: \.size) { i in
                    HStack(spacing: 8) {
                        Text(Fmt.size(i.size)).monospacedDigit().frame(width: 72, alignment: .trailing)
                        if total > 0 {
                            GeometryReader { g in
                                ZStack(alignment: .leading) {
                                    Capsule().fill(.quaternary)
                                    Capsule().fill(Color.folderFill).frame(width: max(2, g.size.width * min(1, Double(max(0, i.size)) / Double(total))))
                                }
                            }
                            .frame(height: 5).accessibilityHidden(true)
                            Text(Fmt.pct(i.size, total)).font(.caption).foregroundStyle(.secondary).monospacedDigit().frame(width: 34, alignment: .trailing)
                        }
                    }
                }
                .width(min: total > 0 ? 190 : 80, ideal: total > 0 ? 220 : 90)
                TableColumn("Conteúdo", value: \.files) { i in
                    Text(i.isDir ? Fmt.files(i.files) : (i.name as NSString).pathExtension.uppercased())
                        .monospacedDigit().foregroundStyle(.secondary).lineLimit(1)
                }
                .width(min: 80, ideal: 115)
                TableColumn(dateTitle, value: \.mtime) { i in
                    Text(i.mtime > 0 ? i.date.formatted(date: .numeric, time: .omitted) : "—").monospacedDigit().foregroundStyle(.secondary)
                }
                .width(min: 80, ideal: 90)
                TableColumn("Finder") { RevealButton(item: $0) }.width(44)
            }
            .contextMenu(forSelectionType: String.self) { ids in
                ItemMenu(items: sorted.filter { ids.contains($0.id) }) { preview = $0.url }
            } primaryAction: { ids in
                guard let i = sorted.first(where: { ids.contains($0.id) }) else { return }
                if i.isDir { model.open(path: i.path) } else { model.reveal([i]) }
            }
            .onKeyPress(.space) { if let i = selected.first { preview = i.url; return .handled }; return .ignored }
            .onDeleteCommand { if !selected.isEmpty { model.askTrash(selected) } }
            .quickLookPreview($preview)

            let s = selected
            if !s.isEmpty { ActionBar(items: s) { preview = $0.url } }
        }
        .onChange(of: items, initial: true) { sorted = items.sorted(using: order); selection.formIntersection(items.map(\.id)) }
        .onChange(of: order) { sorted = items.sorted(using: order) }
    }
}

// MARK: - Mapa (treemap)

struct Tile {
    let item: Item
    let rect: CGRect
    let depth: Int
    let isGroup: Bool     // tem quadrados dentro: o nome vai em uma linha no topo
    let paint: Paint
    let shade: Int        // quantos níveis abaixo de onde a cor começou
    var label: String     // junta "A › B › C" quando cada pasta só tem a próxima dentro
}

enum MapLayout {
    /// Divide `rect` em áreas proporcionais, o mais perto possível de quadrados.
    static func squarify(_ values: [Double], in rect: CGRect) -> [CGRect] {
        var out: [CGRect] = []; out.reserveCapacity(values.count)
        var r = rect, i = 0
        let sum = values.reduce(0, +)
        guard sum > 0, rect.width > 1, rect.height > 1 else { return values.map { _ in .zero } }
        let scale = Double(rect.width * rect.height) / sum
        while i < values.count {
            let side = Double(min(r.width, r.height))
            guard side > 0.5 else { out.append(contentsOf: values[i...].map { _ in CGRect.zero }); break }
            var row: [Double] = [], rowSum = 0.0, worst = Double.infinity, j = i
            while j < values.count {
                let a = values[j] * scale, s = rowSum + a
                let mx = max(row.first ?? a, a)
                let w = max(side * side * mx / (s * s), s * s / (side * side * max(a, 1e-9)))
                if w > worst { break }
                row.append(a); rowSum = s; worst = w; j += 1
            }
            let thick = rowSum / side
            var pos = 0.0
            for a in row {
                let len = a / thick
                out.append(r.width >= r.height
                    ? CGRect(x: r.minX, y: r.minY + pos, width: thick, height: len)
                    : CGRect(x: r.minX + pos, y: r.minY, width: len, height: thick))
                pos += len
            }
            if r.width >= r.height { r = CGRect(x: r.minX + thick, y: r.minY, width: max(0, r.width - thick), height: r.height) }
            else { r = CGRect(x: r.minX, y: r.minY + thick, width: r.width, height: max(0, r.height - thick)) }
            i = j
        }
        return out
    }

    struct Legend: Identifiable { let paint: Paint; let name: String; var id: String { name + "\(paint)" } }

    /// Escolhe até 8 itens para ganhar cor própria. Se um deles toma mais da metade do mapa
    /// (como "Usuários" no disco inteiro), a cor vai para o que está dentro dele.
    private static func colorGroups(_ items: [Item], levels: Int, result: ScanResult?, files: [ObjectIdentifier: [BigFile]]) -> (groups: [(dir: Dir?, path: String, name: String)], opened: Set<ObjectIdentifier>) {
        var opened = Set<ObjectIdentifier>()
        var nodes: [(size: Int64, dir: Dir?, item: Item?, level: Int)] = items.prefix(300).filter { $0.size > 0 }.map { ($0.size, $0.isDir ? result?.find($0.path) : nil, $0, 0) }
        let total = nodes.reduce(0) { $0 + $1.size }
        for _ in 0..<12 {
            guard let i = nodes.indices.max(by: { nodes[$0].size < nodes[$1].size }), nodes[i].size > total / 2,
                  nodes[i].level + 1 < levels,   // só desce até onde o mapa mostra
                  let d = nodes[i].dir, d.dirs.contains(where: { $0.size > 0 }) else { break }
            let level = nodes.remove(at: i).level
            opened.insert(ObjectIdentifier(d))
            // Pasta que só tem outra dentro é desenhada junto com ela, no mesmo nível.
            nodes += d.dirs.filter { $0.size > 0 }.map { ($0.size, $0, nil, Double($0.size) >= Double(d.size) * 0.98 ? level : level + 1) }
            nodes += (files[ObjectIdentifier(d)] ?? []).prefix(8).map { ($0.size, nil, Item($0), level + 1) }
        }
        let top = nodes.sorted { $0.size > $1.size }.prefix(Cat.hues.count)
        return (top.map { ($0.dir, $0.dir?.path ?? $0.item!.path, $0.dir?.name ?? $0.item!.name) }, opened)
    }

    /// Pais vêm antes dos filhos na lista, então o último que contém um ponto é o mais interno.
    static func build(_ items: [Item], size: CGSize, levels: Int, colors: MapColors, result: ScanResult?,
                      files: [ObjectIdentifier: [BigFile]], cats: [ObjectIdentifier: Cat]) -> (tiles: [Tile], legend: [Legend]) {
        var tiles: [Tile] = []
        var dirHue: [ObjectIdentifier: Int] = [:], fileHue: [String: Int] = [:], legend: [Legend] = []
        var holders = Set<ObjectIdentifier>()   // pastas que só envolvem itens coloridos
        if colors == .folder {
            let picked = colorGroups(items, levels: levels, result: result, files: files)
            holders = picked.opened
            for (n, g) in picked.groups.enumerated() {
                if let d = g.dir { dirHue[ObjectIdentifier(d)] = n } else { fileHue[g.path] = n }
                legend.append(Legend(paint: .hue(n), name: g.name))
            }
        }
        func paint(_ item: Item, _ dir: Dir?, _ owner: Dir?, _ inherited: Paint?) -> Paint {
            switch colors {
            case .blue: return .blue
            case .type:
                if let dir { return .cat(dir.forced ?? cats[ObjectIdentifier(dir)] ?? dir.fallback) }
                return .cat(owner?.forced ?? Cat.of(item.name) ?? owner?.fallback ?? .other)
            case .folder:
                if let h = dir.flatMap({ dirHue[ObjectIdentifier($0)] }) ?? fileHue[item.path] { return .hue(h) }
                if let inherited, inherited != .frame { return inherited }
                if let dir, holders.contains(ObjectIdentifier(dir)) { return .frame }
                return .gray
            }
        }

        func place(_ item: Item, _ dir: Dir?, owner: Dir?, _ r: CGRect, _ depth: Int, _ inherited: Paint?, _ shade: Int) {
            guard r.width > 3, r.height > 3 else { return }
            var mine = paint(item, dir, owner, inherited)
            let inner = CGRect(x: r.minX + 4, y: r.minY + 22, width: r.width - 8, height: r.height - 26)
            func leaf() -> Tile { Tile(item: item, rect: r, depth: depth, isGroup: false, paint: mine == .frame ? .gray : mine, shade: mine == inherited ? shade : 0, label: item.name) }
            guard let dir, depth + 1 < levels, inner.width > 44, inner.height > 26 else { tiles.append(leaf()); return }
            var src = dir, label = item.name
            while let only = src.dirs.max(by: { $0.size < $1.size }), only.size > 0, Double(only.size) >= Double(src.size) * 0.98 {
                src = only; label += " › " + only.name
                if mine == .frame { mine = paint(Item(only), only, src, nil) }
            }
            enum Kid { case dir(Dir), file(BigFile) }
            var kids: [(Kid, Int64)] = src.dirs.filter { $0.size > 0 }.map { (.dir($0), $0.size) }
            kids += (files[ObjectIdentifier(src)] ?? []).prefix(80).map { (.file($0), $0.size) }
            kids.sort { $0.1 > $1.1 }
            kids = Array(kids.prefix(80))
            // O que sobra (arquivos pequenos) fica como área vazia da pasta.
            let rest = max(0, src.size - kids.reduce(0) { $0 + $1.1 })
            let rects = squarify(kids.map { Double($0.1) } + [Double(rest)], in: inner)
            let mark = tiles.count
            // Por tipo, a cor fica nos arquivos; a pasta em volta é só moldura.
            let frame: Paint = colors == .type ? .frame : mine
            let level = frame == .frame ? depth : (mine == inherited ? shade : 0)
            tiles.append(Tile(item: item, rect: r, depth: depth, isGroup: true, paint: frame, shade: level, label: label))
            for (k, rr) in zip(kids, rects) where rr.width > 3 && rr.height > 3 {
                switch k.0 {
                case .dir(let d): place(Item(d), d, owner: src, rr, depth + 1, frame, level + 1)
                case .file(let f): place(Item(f), nil, owner: src, rr, depth + 1, frame, level + 1)
                }
            }
            if tiles.count == mark + 1 { tiles[mark] = leaf() }
        }

        let shown = items.filter { $0.size > 0 }.prefix(300)
        let owner = shown.first.flatMap { result?.find($0.folder) }
        for (i, r) in zip(shown, squarify(shown.map { Double($0.size) }, in: CGRect(origin: .zero, size: size))) {
            place(i, i.isDir ? result?.find(i.path) : nil, owner: owner, r, 0, nil, 0)
        }

        let used = Set(tiles.map(\.paint))
        switch colors {
        case .folder:
            legend = legend.filter { used.contains($0.paint) }
            if used.contains(.gray) { legend.append(Legend(paint: .gray, name: "Menores")) }
        case .type: legend = Cat.allCases.filter { used.contains(.cat($0)) }.map { Legend(paint: .cat($0), name: $0.label) }
        case .blue: legend = [Legend(paint: .blue, name: "Pastas (mais escuro = mais fundo)")]
        }
        return (tiles, legend)
    }
}

/// Só redesenha quando o layout muda; passar o mouse não custa nada.
private struct TilesCanvas: View, Equatable {
    let tiles: [Tile]
    let version: Int
    let dark: Bool
    static func == (a: Self, b: Self) -> Bool { a.version == b.version && a.dark == b.dark }

    var body: some View {
        Canvas(rendersAsynchronously: false) { ctx, _ in
            for t in tiles {
                let r = t.rect.insetBy(dx: 1, dy: 1)
                let fill = t.paint.rgb(shade: t.shade, isFile: !t.item.isDir, dark: dark)
                ctx.fill(Path(roundedRect: r, cornerRadius: min(4, r.width / 4, r.height / 4)), with: .color(fill.color))
                guard r.width > 32, r.height > 17 else { continue }
                let ink = fill.ink
                let name = Text(t.label).font(.system(size: 12, weight: .medium)).foregroundStyle(ink)
                let size = Text(Fmt.size(t.item.size)).font(.system(size: 11)).foregroundStyle(ink)
                let w = r.width - 12, x = r.minX + 6
                if t.isGroup {
                    let sw = w > 130 ? ctx.resolve(size).measure(in: CGSize(width: 100, height: 16)).width : 0
                    ctx.draw(name, in: CGRect(x: x, y: r.minY + 3, width: w - sw - (sw > 0 ? 8 : 0), height: 16))
                    if sw > 0 { ctx.draw(size, at: CGPoint(x: r.maxX - 6, y: r.minY + 4), anchor: .topTrailing) }
                } else {
                    ctx.draw(name, in: CGRect(x: x, y: r.minY + 3, width: w, height: 16))
                    if r.height > 34 { ctx.draw(size, in: CGRect(x: x, y: r.minY + 18, width: w, height: 15)) }
                }
            }
        }
    }
}

/// Põe os itens em linha e quebra quando não cabe.
struct FlowLayout: Layout {
    var spacing: CGFloat, lineSpacing: CGFloat
    private func arrange(_ width: CGFloat, _ views: Subviews) -> (CGSize, [CGPoint]) {
        var x: CGFloat = 0, y: CGFloat = 0, line: CGFloat = 0, maxX: CGFloat = 0, out: [CGPoint] = []
        for v in views {
            let s = v.sizeThatFits(.unspecified)
            if x > 0, x + s.width > width { x = 0; y += line + lineSpacing; line = 0 }
            out.append(CGPoint(x: x, y: y)); x += s.width + spacing; line = max(line, s.height); maxX = max(maxX, x - spacing)
        }
        return (CGSize(width: maxX, height: y + line), out)
    }
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize { arrange(proposal.width ?? .infinity, subviews).0 }
    func placeSubviews(in b: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (v, p) in zip(subviews, arrange(b.width, subviews).1) { v.place(at: CGPoint(x: b.minX + p.x, y: b.minY + p.y), proposal: .unspecified) }
    }
}

struct TreeMap: View {
    @Environment(AppModel.self) private var model
    let items: [Item]
    let total: Int64
    var levels = 2
    @AppStorage("mapColors") private var colors = MapColors.folder
    @Environment(\.colorScheme) private var scheme
    @Binding var selection: Set<String>
    @State private var hover: CGPoint?
    @State private var preview: URL?
    @State private var tiles: [Tile] = []
    @State private var legend: [MapLayout.Legend] = []
    @State private var version = 0
    @State private var lastTap = (id: "", time: Date.distantPast)

    private func layout(_ size: CGSize) {
        (tiles, legend) = MapLayout.build(items, size: size, levels: levels, colors: colors, result: model.result,
                                          files: model.filesByDir(), cats: colors == .type ? model.mainCats() : [:])
        version += 1
    }
    private func tile(at p: CGPoint) -> Tile? { tiles.last { $0.rect.contains(p) } }

    private func outline(_ t: Tile, _ color: Color, _ width: CGFloat) -> some View {
        RoundedRectangle(cornerRadius: 4).strokeBorder(color, lineWidth: width)
            .frame(width: max(0, t.rect.width - 2), height: max(0, t.rect.height - 2))
            .offset(x: t.rect.minX + 1, y: t.rect.minY + 1)
            .allowsHitTesting(false)
    }

    var body: some View {
        let chosen = tiles.filter { selection.contains($0.item.id) }
        let hot = hover.flatMap(tile(at:))
        VStack(spacing: 0) {
            GeometryReader { geo in
                TilesCanvas(tiles: tiles, version: version, dark: scheme == .dark).equatable()
                    .contentShape(Rectangle())
                    .overlay(alignment: .topLeading) {
                        ZStack(alignment: .topLeading) {
                            if let hot { outline(hot, .primary.opacity(0.75), 2) }
                            // Contorno duplo: aparece sobre qualquer cor.
                            ForEach(chosen, id: \.item.id) { outline($0, .black, 5); outline($0, .white, 3) }
                        }
                    }
                    .onContinuousHover { if case .active(let p) = $0 { hover = p } else { hover = nil } }
                    .gesture(SpatialTapGesture().onEnded { g in
                        guard let i = tile(at: g.location)?.item else { return }
                        let now = Date(), double = lastTap.id == i.id && now.timeIntervalSince(lastTap.time) < NSEvent.doubleClickInterval
                        lastTap = double ? ("", .distantPast) : (i.id, now)
                        if double {
                            if i.isDir { model.open(path: i.path) } else { model.reveal([i]) }
                        } else if NSEvent.modifierFlags.contains(.command) { selection.formSymmetricDifference([i.id]) }
                        else { selection = [i.id] }
                    })
                    .contextMenu { if let i = hot?.item { ItemMenu(items: [i]) { preview = $0.url } } }
                    .overlay(alignment: .topLeading) {
                        if let p = hover, let i = hot?.item {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(i.name).fontWeight(.medium).lineLimit(2)
                                Text("\(Fmt.size(i.size)) · \(Fmt.pct(i.size, total))" + (i.isDir ? " · \(Fmt.files(i.files))" : "")).font(.caption).foregroundStyle(.secondary)
                                if case .cat(let c) = hot?.paint { Text(c.label).font(.caption).foregroundStyle(.secondary) }
                            }
                            .padding(8).frame(maxWidth: 260, alignment: .leading).fixedSize(horizontal: false, vertical: true)
                            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 7))
                            .offset(x: min(p.x + 14, max(0, geo.size.width - 270)), y: p.y > geo.size.height - 80 ? p.y - 64 : p.y + 16)
                            .allowsHitTesting(false)
                        }
                    }
                    .onChange(of: geo.size, initial: true) { layout(geo.size) }
                    .onChange(of: items) { layout(geo.size) }
                    .onChange(of: colors) { layout(geo.size) }
                    .accessibilityLabel("Mapa de espaço. Use a página Pastas para ler os itens em lista.")
            }
            .padding(10)
            .quickLookPreview($preview)
            HStack(spacing: 12) {
                Picker("Cores", selection: $colors) { ForEach(MapColors.allCases) { Text($0.rawValue).tag($0) } }.fixedSize()
                FlowLayout(spacing: 12, lineSpacing: 4) {
                    ForEach(legend) { l in
                        HStack(spacing: 5) {
                            RoundedRectangle(cornerRadius: 2.5).fill(l.paint.rgb(shade: 0, isFile: false, dark: scheme == .dark).color).frame(width: 11, height: 11)
                            Text(l.name).lineLimit(1).truncationMode(.middle).frame(maxWidth: 150, alignment: .leading).fixedSize(horizontal: l.name.count < 22, vertical: true)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .font(.callout).controlSize(.small)
            .padding(.horizontal, 14).padding(.bottom, 8)
            if !chosen.isEmpty { ActionBar(items: chosen.map(\.item)) { preview = $0.url } }
        }
    }
}
