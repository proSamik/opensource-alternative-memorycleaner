import ServiceManagement
import SwiftUI

struct Panel: View {
    @ObservedObject var m: Model
    @State private var open: Category?
    @State private var settings = false
    @State private var login = SMAppService.mainApp.status == .enabled
    @State private var height: CGFloat = 700
    var maxHeight: CGFloat = .infinity
    var resized: (CGFloat) -> Void = { _ in }

    /// As tall as its content, and scrolls when that would not fit on the screen.
    var body: some View {
        ScrollView {
            content.background(GeometryReader { g in
                Color.clear.onAppear { height = g.size.height; resized(height) }.onChange(of: g.size.height) { _, h in height = h; resized(h) }
            })
        }
        .scrollBounceBehavior(.basedOnSize)
        .frame(width: 370, height: min(height, maxHeight))
    }

    private var content: some View {
        VStack(spacing: 10) {
            header
            if let t = m.message {
                HStack(alignment: .top) {
                    Label(t, systemImage: "checkmark.circle.fill").font(.callout).fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    Button { m.message = nil } label: { Image(systemName: "xmark") }.buttonStyle(.borderless).accessibilityLabel("Dismiss")
                }.padding(10).background(.green.opacity(0.22), in: RoundedRectangle(cornerRadius: 9))
            }
            if settings { settingsView }
            memory
            cpu
            disk
        }
        .padding(12)
        .frame(width: 370)
        .fixedSize(horizontal: false, vertical: true)
    }

    private var header: some View {
        HStack {
            Text("Raccoon Cleaner").font(.headline)
            Spacer()
            Menu {
                Section("Mole") {
                    Button("Preview Clean (Dry Run)") { m.terminal("mo clean --dry-run") }
                    Button("Deep Clean") { m.terminal("mo clean") }
                    Button("Optimize") { m.terminal("mo optimize") }
                    Button("Remove Project Build Files") { m.terminal("mo purge") }
                    Button("Uninstall Apps Completely") { m.terminal("mo uninstall") }
                    Button("Explore Disk") { m.terminal("mo analyze") }
                }
                Section("System") {
                    Button("Open htop") { m.terminal("htop") }
                    Button("Purge Memory as Admin") { m.deepPurge() }
                }
            } label: { Image(systemName: "wrench.and.screwdriver") }
                .menuStyle(.borderlessButton).fixedSize().help("Tools")
            Button { settings.toggle() } label: { Image(systemName: "gearshape") }.buttonStyle(.borderless).help("Settings")
        }
    }

    private var settingsView: some View {
        card {
            Picker("Menu bar shows", selection: m.$metric) { ForEach(["Memory", "CPU", "Disk"], id: \.self) { Text($0) } }
            Toggle("Open at login", isOn: $login).onChange(of: login) { _, on in
                do { on ? try SMAppService.mainApp.register() : try SMAppService.mainApp.unregister() }
                catch { m.message = error.localizedDescription; login = SMAppService.mainApp.status == .enabled }
            }
            HStack {
                VStack(alignment: .leading) { Text("Move the icon"); Text("The notch hides icons from the left first").font(.caption).foregroundStyle(.secondary) }
                Spacer()
                Button("Left End") { m.moveIcon(false) }
                Button("Right End") { m.moveIcon(true) }
            }.help("You can also hold ⌘ and drag the icon")
            Divider()
            Picker("Open as", selection: m.$window) { Text("Menu").tag(false); Text("Window").tag(true) }.pickerStyle(.segmented)
                .onChange(of: m.window) { m.onLayout() }
            if m.window {
                HStack(alignment: .top) {
                    VStack(alignment: .leading) { Text("Position"); Text("Or drag the window anywhere").font(.caption).foregroundStyle(.secondary) }
                    Spacer()
                    Grid(horizontalSpacing: 3, verticalSpacing: 3) {
                        ForEach(0..<3) { row in
                            GridRow { ForEach(0..<3) { col in
                                let i = row * 3 + col
                                Button { m.position = i; m.onLayout() } label: {
                                    RoundedRectangle(cornerRadius: 3).fill(m.position == i ? Color.accentColor : .gray.opacity(0.35)).frame(width: 30, height: 18)
                                }.buttonStyle(.plain).accessibilityLabel(["Top", "Middle", "Bottom"][row] + " " + ["left", "centre", "right"][col])
                            } }
                        }
                    }
                }
                Toggle("Keep window in front", isOn: m.$inFront).onChange(of: m.inFront) { m.onLayout() }
            }
            Text("Widget: right-click the desktop, choose Edit Widgets and search for Raccoon.").font(.caption).foregroundStyle(.secondary)
            Divider()
            HStack {
                Button("Full Disk Access…") {
                    NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")!)
                }.help("Lets scans see the Trash and protected folders without asking for each one")
                Spacer()
                Button("Quit Raccoon Cleaner") { NSApp.terminate(nil) }
            }
        }
    }

    private var memory: some View {
        card {
            title("Memory", m.mem.fraction)
            StackBar(total: m.mem.total, parts: [(m.mem.app, .blue), (m.mem.wired, .orange), (m.mem.compressed, .purple), (m.mem.cached, .gray)])
            HStack(spacing: 6) {
                legend("App", m.mem.app, .blue); legend("Wired", m.mem.wired, .orange)
                legend("Compressed", m.mem.compressed, .purple); legend("Cached", m.mem.cached, .gray)
            }
            Text("\(mb(m.mem.used)) used of \(mb(m.mem.total)), \(mb(m.mem.free)) free, \(mb(m.mem.swapUsed)) swap")
                .font(.caption).foregroundStyle(.secondary)
            Divider()
            HStack {
                Text("Heavy apps").font(.subheadline)
                Spacer()
                Picker("Sort by", selection: m.$sortByCPU) { Text("Memory").tag(false); Text("CPU").tag(true) }
                    .pickerStyle(.segmented).labelsHidden().controlSize(.mini).fixedSize()
                    .onChange(of: m.sortByCPU) { m.pickedApp = nil; m.tick() }
            }
            // Six and a half rows, so that it is clear the list goes on.
            ScrollView {
                LazyVStack(spacing: 7) { ForEach(m.apps) { AppRow(app: $0, m: m) } }.padding(.trailing, m.apps.count > 6 ? 10 : 0)
            }.frame(height: 6.5 * 25)
            Button { m.freeMemory() } label: {
                Text(m.freeing ? "Freeing…" : "Free Up Memory").frame(maxWidth: .infinity).padding(.vertical, 3)
            }.buttonStyle(.borderedProminent).disabled(m.freeing)
            HStack {
                Toggle("Free up automatically above \(Int(m.threshold))%", isOn: m.$autoFree).font(.caption).toggleStyle(.checkbox)
                Spacer()
                Slider(value: m.$threshold, in: 60...95).controlSize(.mini).frame(width: 90).disabled(!m.autoFree)
                    .accessibilityLabel("Memory level for automatic cleaning")
            }
        }
    }

    private var cpu: some View {
        card {
            title("CPU", m.cpu.total)
            // At most 12 in a row, so the numbers stay readable on Macs with more cores.
            let n = m.cpu.cores.count, rows = max(1, (n + 11) / 12), perRow = max(1, (n + rows - 1) / rows)
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 4), count: perRow), spacing: 6) {
                ForEach(Array(m.cpu.cores.enumerated()), id: \.offset) { i, load in
                    VStack(spacing: 2) {
                        GeometryReader { g in
                            ZStack(alignment: .bottom) {
                                RoundedRectangle(cornerRadius: 3).fill(.quaternary)
                                RoundedRectangle(cornerRadius: 3).fill(color(load)).frame(height: max(2, g.size.height * load))
                            }
                        }.frame(height: rows == 1 ? 30 : 22)
                        Text("\(Int(load * 100))").font(.system(size: 9).monospacedDigit()).foregroundStyle(.secondary)
                    }.accessibilityLabel("Core \(i + 1), \(Int(load * 100)) percent")
                }
            }
            Text("Load average " + loadAverage().map { String(format: "%.2f", $0) }.joined(separator: "  "))
                .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
        }
    }

    private var disk: some View {
        card {
            title("Disk", m.disk.fraction)
            StackBar(total: m.disk.total, parts: [(max(0, m.disk.used - known), .gray)] + Category.allCases.map { (m.size($0), $0.color) })
            Text("\(bytes(m.disk.used)) used of \(bytes(m.disk.total)), \(bytes(m.disk.free)) free").font(.caption).foregroundStyle(.secondary)
            ForEach(Category.allCases) { c in
                if let list = m.items[c] {
                    Button { open = open == c ? nil : c } label: {
                        HStack {
                            Image(systemName: open == c ? "chevron.down" : "chevron.right").font(.caption).frame(width: 12)
                            Circle().fill(c.color).frame(width: 8, height: 8)
                            VStack(alignment: .leading, spacing: 0) {
                                Text(c.rawValue)
                                Text(c.about).font(.caption2).foregroundStyle(.secondary)
                            }
                            Spacer()
                            VStack(alignment: .trailing, spacing: 0) {
                                Text(bytes(m.size(c))).monospacedDigit()
                                if m.size(c, ticked: true) > 0 {
                                    Text("\(bytes(m.size(c, ticked: true))) selected").font(.caption2.monospacedDigit()).foregroundStyle(Color.accentColor)
                                }
                            }
                        }.contentShape(Rectangle())
                    }.buttonStyle(.plain)
                    if open == c { rows(c, list) }
                }
            }
            if let c = m.cleaning {
                ProgressView(value: Double(c.done), total: Double(max(1, c.total))) {
                    HStack { ProgressView().controlSize(.small); Text(c.name.isEmpty ? "Cleaning…" : "Cleaning \(c.name)").lineLimit(1).truncationMode(.middle) }
                } currentValueLabel: { Text("\(bytes(c.done)) of \(bytes(c.total))").monospacedDigit() }
            } else if let q = m.question {
                Text("Clean \(bytes(m.tickedSize))?").font(.headline)
                Text(q).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                HStack {
                    Button { m.question = nil } label: { Text("Cancel").frame(maxWidth: .infinity).padding(.vertical, 3) }
                    Button { m.clean() } label: { Text("Clean").frame(maxWidth: .infinity).padding(.vertical, 3) }.buttonStyle(.borderedProminent).tint(.red)
                }
            } else if m.items.isEmpty && m.scanning == nil {
                Text("Finds junk, duplicates, apps and large files. Nothing is removed until you confirm.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Button { m.scan() } label: { Text("Scan Storage").frame(maxWidth: .infinity).padding(.vertical, 3) }.buttonStyle(.borderedProminent)
            } else {
                // The clean button is only there when something is selected.
                HStack {
                    if let s = m.scanning { ProgressView().controlSize(.mini); Text(s) }
                    else {
                        Text(m.tickedSize == 0 ? "Open a list to select" : "Only selected items are removed")
                        Spacer()
                        Button("mo clean") { m.terminal("mo clean") }.controlSize(.small).help("Deep clean with Mole in Terminal")
                        Button("Scan Again") { m.scan() }.controlSize(.small)
                    }
                }.font(.caption).foregroundStyle(.secondary).frame(minHeight: 20)
                if m.tickedSize > 0 {
                    Button { m.askToClean() } label: { Text("Clean \(bytes(m.tickedSize))…").frame(maxWidth: .infinity).padding(.vertical, 3) }
                        .buttonStyle(.borderedProminent).disabled(m.scanning != nil)
                }
            }
        }
    }
    private var known: Int64 { Category.allCases.reduce(0) { $0 + m.size($1) } }

    private func rows(_ c: Category, _ list: [Item]) -> some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 5) {
                if list.isEmpty { Text("Nothing found").font(.caption).foregroundStyle(.secondary) }
                ForEach(list) { i in
                    HStack {
                        Toggle(i.name, isOn: Binding(get: { i.ticked }, set: { select(i, in: c, $0) })).labelsHidden().toggleStyle(.checkbox).disabled(m.cleaning != nil || m.question != nil)
                        VStack(alignment: .leading, spacing: 0) {
                            Text(i.name).lineLimit(1).truncationMode(.middle)
                            Text(i.detail).font(.caption2).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                        }.contentShape(Rectangle()).onTapGesture { if m.cleaning == nil && m.question == nil { select(i, in: c, !i.ticked) } }
                        Spacer()
                        Text(bytes(i.size)).font(.caption.monospacedDigit())
                        Button { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: i.path)]) }
                            label: { Image(systemName: "magnifyingglass") }.buttonStyle(.borderless).help("Show in Finder")
                    }.help(i.path)
                }
            }.padding(.leading, 18).padding(.trailing, 10)
        }.frame(height: 170)
    }

    private func select(_ i: Item, in c: Category, _ on: Bool) {
        if let n = m.items[c]?.firstIndex(where: { $0.path == i.path }) { m.items[c]?[n].ticked = on }
    }
    private func mb(_ n: Int64) -> String { bytes(n, memory: true) }
    private func title(_ t: String, _ f: Double) -> some View {
        HStack(spacing: 6) {
            Text(t).font(.headline)
            Spacer()
            Circle().fill(color(f)).frame(width: 9, height: 9)
            Text("\(Int((f * 100).rounded()))%").font(.title3.bold().monospacedDigit())
        }
    }
    private func legend(_ t: String, _ n: Int64, _ c: Color) -> some View {
        HStack(spacing: 3) { Circle().fill(c).frame(width: 6, height: 6); Text("\(t) \(mb(n))") }.font(.system(size: 9)).lineLimit(1).minimumScaleFactor(0.7)
    }
    private func card<V: View>(@ViewBuilder _ v: () -> V) -> some View {
        VStack(alignment: .leading, spacing: 7, content: v).frame(maxWidth: .infinity, alignment: .leading).padding(10).background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 9))
    }
}

struct AppRow: View {
    let app: AppUsage
    @ObservedObject var m: Model
    @State private var ready = false        // false for a moment, so that a double click cannot land on Quit
    private var picked: Bool { m.pickedApp == app.id }
    var body: some View {
        HStack(spacing: 6) {
            Image(nsImage: NSWorkspace.shared.icon(forFile: app.id)).resizable().frame(width: 16, height: 16)
            Text(app.name).lineLimit(1)
            Spacer()
            if picked {
                Group {
                    Button("Quit") { m.quit(app); m.pickedApp = nil }
                    Button("Force") { m.quit(app, force: true); m.pickedApp = nil }
                }.controlSize(.mini).disabled(!ready)
                    .task { try? await Task.sleep(for: .seconds(0.5)); ready = true }.onDisappear { ready = false }
            }
            Text(app.cpu > 0 && app.cpu < 0.01 ? "<1% CPU" : "\(Int(app.cpu * 100))% CPU").foregroundStyle(.secondary).frame(width: 70, alignment: .trailing)
            Text(bytes(app.memory, memory: true)).frame(width: 66, alignment: .trailing)
        }
        .font(.callout.monospacedDigit()).frame(height: 18)
        .background(RoundedRectangle(cornerRadius: 5).fill(.quaternary).padding(-3).opacity(picked ? 1 : 0))
        .contentShape(Rectangle()).onTapGesture { m.pickedApp = picked ? nil : app.id }
        .accessibilityAction(named: picked ? "Hide Quit buttons" : "Show Quit buttons") { m.pickedApp = picked ? nil : app.id }
        .help("\(app.pids.count) process\(app.pids.count == 1 ? "" : "es"). 100% CPU is one full core. Click for Quit and Force.")
    }
}

struct StackBar: View {
    let total: Int64, parts: [(Int64, Color)]
    var body: some View {
        GeometryReader { g in
            HStack(spacing: 1) {
                ForEach(parts.indices, id: \.self) { i in
                    Rectangle().fill(parts[i].1).frame(width: max(0, g.size.width * Double(parts[i].0) / Double(max(1, total)) - 1))
                }
                Spacer(minLength: 0)
            }.background(.quaternary)
        }.frame(height: 11).clipShape(RoundedRectangle(cornerRadius: 3)).accessibilityHidden(true)
    }
}

extension Category {
    var color: Color { switch self { case .junk: .blue; case .duplicates: .purple; case .apps: .orange; case .large: .yellow } }
    var about: String {
        switch self {
        case .junk: "Caches, logs and the Trash"
        case .duplicates: "Extra copies of the same file"
        case .apps: "Apps you could uninstall"
        case .large: "Big files, or unused for a year"
        }
    }
}
