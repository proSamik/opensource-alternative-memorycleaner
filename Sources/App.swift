import AppKit
import ServiceManagement
import SwiftUI

@MainActor final class Model: ObservableObject {
    @Published var mem = Memory.read()
    @Published var cpu = CPU()
    @Published var disk = Disk.read()
    @Published var apps: [AppUsage] = []
    @Published var pickedApp: String?                // the app clicked in the list, which shows its Quit buttons
    @Published var items: [Category: [Item]] = [:]
    @Published var scanning: String?
    @Published var freeing = false
    @Published var message: String?
    @Published var question: String?                // asked in the panel before anything is removed
    @Published var cleaning: (name: String, done: Int64, total: Int64)?
    @AppStorage("metric") var metric = "Memory"
    @AppStorage("autoFree") var autoFree = false
    @AppStorage("threshold") var threshold = 85.0
    @AppStorage("sortByCPU") var sortByCPU = false
    @AppStorage("window") var window = false               // false: under the menu bar icon
    @AppStorage("position") var position = 2               // 3x3 grid, left to right, top to bottom. -1: where it was dragged
    @AppStorage("corner") var corner = ""
    @AppStorage("inFront") var inFront = true
    @AppStorage("wasOpen") var wasOpen = false
    @AppStorage("widget") var widget = false
    @AppStorage("widgetInFront") var widgetInFront = false
    @AppStorage("widgetCorner") var widgetCorner = ""
    var onTick: () -> Void = {}
    var onLayout: () -> Void = {}
    var visible = false { didSet { if visible { tick() } } }
    private var processes = Processes(), lastFree = Date.distantPast, timer: Timer?

    func start() {
        cpu.sample()
        timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.tick() } }
        timer?.tolerance = 0.5
        tick()
    }

    func tick() {
        mem = .read(); cpu.sample()
        if visible {                    // the process list is only read while the panel is open
            disk = .read()
            let now = processes.sample().sorted { sortByCPU ? $0.cpu > $1.cpu : $0.memory > $1.memory }
            if !now.contains(where: { $0.id == pickedApp }) { pickedApp = nil }
            // The order stays put while an app is picked, so its Quit buttons never move away from the pointer.
            let place = pickedApp == nil ? [:] : Dictionary(uniqueKeysWithValues: apps.enumerated().map { ($1.id, $0) })
            apps = pickedApp == nil ? now : now.filter { place[$0.id] != nil }.sorted { place[$0.id]! < place[$1.id]! } + now.filter { place[$0.id] == nil }
        } else if metric == "Disk" || widget { disk = .read() }
        if autoFree, mem.fraction * 100 >= threshold, cpu.total < 0.3, Date().timeIntervalSince(lastFree) > 600 { freeMemory() }
        onTick()
    }

    var fraction: Double { metric == "CPU" ? cpu.total : metric == "Disk" ? disk.fraction : mem.fraction }

    func freeMemory() {
        guard !freeing else { return }
        freeing = true; lastFree = Date()
        Task.detached(priority: .userInitiated) {
            let gained = Memory.freeUp()
            await MainActor.run {
                self.freeing = false; self.tick()
                self.message = gained > 50 << 20 ? "Freed \(bytes(gained, memory: true)) of cached memory"
                    : "Nothing to free. Quit a heavy app to get more memory."
            }
        }
    }

    /// Apple's own `purge`, which needs an admin password.
    func deepPurge() {
        let before = Memory.read().free
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        p.arguments = ["-e", "do shell script \"/usr/sbin/purge\" with administrator privileges"]
        p.terminationHandler = { p in
            let gained = max(0, Memory.read().free - before), ok = p.terminationStatus == 0
            Task { @MainActor in self.message = ok ? "Purge freed \(bytes(gained, memory: true))" : "Purge was cancelled" }
        }
        try? p.run()
    }

    /// After a clean the lists are read again with nothing ticked, so what is left cannot be cleaned by accident.
    func scan(afterCleaning: Bool = false) {
        guard scanning == nil else { return }
        scanning = "Scanning…"
        if !afterCleaning { message = nil }
        Task.detached(priority: .userInitiated) {
            let start = Date()
            func set(_ c: Category, _ v: [Item], _ next: String?) async {
                await MainActor.run {
                    var v = v
                    if afterCleaning {
                        let ticked = Set((self.items[c] ?? []).filter(\.ticked).map(\.path))      // ticked while scanning
                        for i in v.indices { v[i].ticked = ticked.contains(v[i].path) }
                    }
                    self.items[c] = v; self.scanning = next
                }
            }
            await set(.junk, Scanner.junk(), "Measuring applications…")
            await set(.apps, Scanner.applications(), "Looking for large files…")
            let files = Scanner.userFiles()
            await set(.large, Scanner.large(files), "Comparing duplicates…")
            await set(.duplicates, Scanner.duplicates(files), nil)
            let s = Int(Date().timeIntervalSince(start).rounded())
            await MainActor.run { self.disk = .read(); if !afterCleaning { self.message = String(format: "Scan finished in %02d:%02d", s / 60, s % 60) } }
        }
    }

    func size(_ c: Category, ticked: Bool = false) -> Int64 {
        (items[c] ?? []).reduce(0) { $0 + (!ticked || $1.ticked ? $1.size : 0) }
    }
    var tickedSize: Int64 { Category.allCases.reduce(0) { $0 + size($1, ticked: true) } }

    private var picked: [(Category, [Item])] {
        Category.allCases.map { c in (c, (items[c] ?? []).filter(\.ticked)) }.filter { !$1.isEmpty }
    }

    func askToClean() {
        let junk = size(.junk, ticked: true), rest = tickedSize - junk
        var text: [String] = []
        if junk > 0 { text.append("\(bytes(junk)) of junk will be deleted for good.") }
        if picked.contains(where: { $0.0 == .junk && $0.1.contains { $0.path.hasSuffix("/.Trash") } }) { text.append("This empties your Trash.") }
        if rest > 0 { text.append("\(bytes(rest)) of apps and files will move to the Trash. Empty it to get the space back.") }
        message = nil
        question = text.joined(separator: " ")
    }

    func clean() {
        let picked = picked, total = tickedSize
        question = nil
        cleaning = ("", 0, total)
        Task.detached(priority: .userInitiated) {
            var done: Int64 = 0, skipped: [String] = [], seen: Int64 = 0
            for (c, list) in picked {
                let r = Scanner.clean(list, in: c) { item in
                    let before = seen
                    seen += item.size
                    Task { @MainActor in if self.cleaning != nil { self.cleaning = (item.name, before, total) } }
                }
                done += r.done; skipped += r.skipped
                await MainActor.run {
                    // One file can be listed as both large and duplicate.
                    for k in Category.allCases { self.items[k]?.removeAll { r.cleaned.contains($0.path) } }
                }
            }
            let (total, left) = (done, skipped)
            await MainActor.run {
                self.cleaning = nil; self.disk = .read()
                self.message = "Cleaned \(bytes(total)). \(bytes(self.disk.free)) free now" + (left.isEmpty ? "" : ". Skipped \(left.count): " + left.prefix(3).joined(separator: ", "))
                for k in Category.allCases { for i in (self.items[k] ?? []).indices { self.items[k]?[i].ticked = false } }
                self.scan(afterCleaning: true)
            }
        }
    }

    func quit(_ app: AppUsage, force: Bool = false) {
        if force || app.running == nil {
            guard ask("\(force ? "Force quit" : "Stop") \(app.name)?", "Unsaved work in it will be lost.", force ? "Force Quit" : "Stop") else { return }
        }
        if let r = app.running { _ = force ? r.forceTerminate() : r.terminate() }
        else { app.pids.forEach { kill($0, force ? SIGKILL : SIGTERM) } }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { self.tick() }
    }

    /// Runs a command-line tool in the user's own terminal, so its prompts and previews stay visible.
    func terminal(_ command: String) {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("raccooncleaner.command")
        let tool = command.split(separator: " ")[0], brew = tool == "mo" ? "mole" : String(tool)
        let script = """
        #!/bin/zsh
        export PATH="/opt/homebrew/bin:/usr/local/bin:$PATH"
        clear
        command -v \(tool) >/dev/null || { echo "\(tool) is not installed. Install it with: brew install \(brew)"; exit 1; }
        \(command)
        """
        try? script.write(to: url, atomically: true, encoding: .utf8)
        try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
        NSWorkspace.shared.open(url)
    }

    private func ask(_ title: String, _ text: String, _ button: String) -> Bool {
        let a = NSAlert()
        a.messageText = title; a.informativeText = text
        a.addButton(withTitle: button); a.addButton(withTitle: "Cancel")
        NSApp.activate(ignoringOtherApps: true)
        return a.runModal() == .alertFirstButtonReturn
    }
}

/// A borderless window that shows SwiftUI content and takes clicks, but never the keyboard: typing stays in the app in use.
final class FloatPanel: NSPanel {
    private final class Host<V: View>: NSHostingView<V> { override func acceptsFirstMouse(for e: NSEvent?) -> Bool { true } }
    override var canBecomeKey: Bool { false }
    init<V: View>(_ view: V, size: NSSize) {
        super.init(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isReleasedWhenClosed = false; hidesOnDeactivate = false
        backgroundColor = .clear; isOpaque = false; hasShadow = true
        let host = Host(rootView: view.environment(\.controlActiveState, .key))      // without this the buttons look switched off
        host.sizingOptions = []
        contentView = host
    }
}

@MainActor final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    let model = Model()
    var item: NSStatusItem!
    var panel: FloatPanel?, widget: FloatPanel?
    private var height: CGFloat = 700, placing = false
    private var clicks: [Any] = [], typing: Timer?

    func applicationDidFinishLaunching(_ n: Notification) {
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.button?.action = #selector(toggle)
        item.button?.target = self
        item.button?.imagePosition = .imageLeading
        item.button?.font = .monospacedDigitSystemFont(ofSize: 13, weight: .regular)
        model.onTick = { [unowned self] in
            let f = model.fraction
            item.button?.title = " \(Int((f * 100).rounded()))%"
            item.button?.image = ring(f)
        }
        model.onLayout = { [unowned self] in place(); updateWidget(); watchOutside() }
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.model.onLayout() }
        }
        model.start()
        updateWidget()
        // A window that was open when the app quit opens again.
        if CommandLine.arguments.contains("--open") || model.window && model.wasOpen { DispatchQueue.main.asyncAfter(deadline: .now() + 1) { self.show() } }
    }

    /// The menu bar icon opens and closes the panel.
    @objc func toggle() {
        guard let w = panel, w.isVisible else { return show() }
        if !w.occlusionState.contains(.visible) { return show() }        // covered by other windows, so bring it back
        hide()
    }
    /// The panel is kept for the next time, because memory grows with every new one.
    private func hide() {
        panel?.orderOut(nil)
        model.visible = false; model.pickedApp = nil; model.wasOpen = false
        watchOutside()
    }

    /// Under the icon, the panel also goes away on the second click outside it, however long after the first,
    /// or when you type in another app. A click inside starts the count again. As a window it always stays.
    private func watchOutside() {
        clicks.forEach(NSEvent.removeMonitor); clicks = []
        typing?.invalidate(); typing = nil
        guard panel?.isVisible == true, !model.window else { return }
        var outside = 0
        clicks = [NSEvent.addGlobalMonitorForEvents(matching: .leftMouseDown) { [weak self] _ in
            outside += 1
            if outside > 1 { MainActor.assumeIsolated { self?.hide() } }
        }, NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { outside = 0; return $0 }].compactMap { $0 }
        // macOS only says how many keys were pressed, not which ones, so this needs no permission.
        @Sendable nonisolated func count() -> UInt32 { CGEventSource.counterForEventType(.combinedSessionState, eventType: .keyDown) }
        var seen = count(), last = Date.distantPast
        typing = Timer.scheduledTimer(withTimeInterval: 0.15, repeats: true) { [weak self] _ in
            let now = count(), new = now &- seen
            seen = now
            guard new > 0 else { return }
            let shortcut = !CGEventSource.flagsState(.combinedSessionState).isDisjoint(with: [.maskCommand, .maskControl])
            MainActor.assumeIsolated {
                if shortcut || NSApp.modalWindow != nil { return }
                if new > 1 || Date().timeIntervalSince(last) < 1 { self?.hide() } else { last = Date() }
            }
        }
    }
    func applicationShouldHandleReopen(_ s: NSApplication, hasVisibleWindows f: Bool) -> Bool { show(); return false }

    private func show() {
        model.visible = true        // loads the app list first, so the panel opens at its full size
        if panel == nil {
            let w = FloatPanel(Panel(m: model, resized: { [weak self] h in self?.height = h; self?.place() })
                .frame(maxHeight: .infinity, alignment: .top)
                .background(Color(nsColor: .windowBackgroundColor)).clipShape(RoundedRectangle(cornerRadius: 12)), size: NSSize(width: 370, height: height))
            w.title = "Raccoon Cleaner"
            w.delegate = self
            panel = w
            w.contentView?.layoutSubtreeIfNeeded()
        }
        model.wasOpen = true
        place()
        panel?.orderFrontRegardless()
        watchOutside()
    }

    /// Under the menu bar icon, or as a window in one of nine positions or wherever it was dragged.
    private func place() {
        guard let w = panel else { return }
        let icon = item.button?.window
        let area = ((w.isVisible ? w.screen : nil) ?? icon?.screen ?? NSScreen.main ?? NSScreen.screens[0]).visibleFrame
        w.level = !model.window || model.inFront ? .floating : .normal
        w.isMovableByWindowBackground = model.window
        w.collectionBehavior = !model.window || model.inFront ? [.canJoinAllSpaces, .fullScreenAuxiliary] : [.managed]
        var size = NSSize(width: 370, height: min(height, area.height - 16)), origin: NSPoint
        let dropped = NSPointFromString(model.corner)       // the top left corner, so the panel grows downwards
        if !model.window, let icon {
            let room = (icon.screen ?? NSScreen.screens[0]).visibleFrame
            size.height = min(height, room.height - 16)
            origin = NSPoint(x: min(max(icon.frame.midX - 185, room.minX + 8), room.maxX - 378), y: min(icon.frame.minY, room.maxY) - 6 - size.height)
        } else if model.position < 0, let s = NSScreen.screens.first(where: { $0.frame.insetBy(dx: -1, dy: -1).contains(NSPoint(x: dropped.x + 185, y: dropped.y - 20)) }) {
            size.height = min(height, s.visibleFrame.height)
            origin = NSPoint(x: dropped.x, y: max(dropped.y - size.height, s.visibleFrame.minY))
        } else {
            origin = grid(model.position < 0 ? 2 : model.position, size, area)
        }
        placing = true
        w.setFrame(NSRect(origin: origin, size: size), display: true)
        w.invalidateShadow()
        placing = false
    }
    private func grid(_ i: Int, _ size: NSSize, _ area: NSRect) -> NSPoint {
        let a = area.insetBy(dx: 8, dy: 8)
        return NSPoint(x: a.minX + (a.width - size.width) * CGFloat(i % 3) / 2, y: a.maxY - size.height - (a.height - size.height) * CGFloat(i / 3) / 2)
    }

    /// The small live view on the desktop. It uses the numbers the menu bar already reads, so it costs almost nothing.
    private func updateWidget() {
        guard model.widget else { widget?.close(); widget = nil; return }
        let size = NSSize(width: 270, height: 112)
        if widget == nil {
            let w = FloatPanel(Widget(m: model), size: size)
            w.title = "Raccoon Cleaner Widget"
            w.isMovableByWindowBackground = true
            w.delegate = self
            widget = w
        }
        guard let w = widget else { return }
        w.level = model.widgetInFront ? .floating : NSWindow.Level(Int(CGWindowLevelForKey(.desktopIconWindow)) + 1)
        w.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        let saved = NSRect(origin: NSPointFromString(model.widgetCorner), size: size)
        let fits = model.widgetCorner != "" && NSScreen.screens.contains { $0.frame.contains(NSPoint(x: saved.midX, y: saved.midY)) }
        placing = true
        w.setFrame(NSRect(origin: fits ? saved.origin : grid(8, size, (NSScreen.main ?? NSScreen.screens[0]).visibleFrame), size: size), display: true)
        placing = false
        w.orderFrontRegardless()
    }

    func windowDidMove(_ n: Notification) {
        guard !placing, let w = n.object as? NSWindow, w.isVisible else { return }
        if w === widget { model.widgetCorner = NSStringFromPoint(w.frame.origin) }
        if w === panel, model.window { model.corner = NSStringFromPoint(NSPoint(x: w.frame.minX, y: w.frame.maxY)); model.position = -1 }
    }
    /// The app list is not read while other windows cover the panel.
    func windowDidChangeOcclusionState(_ n: Notification) {
        guard let w = panel, n.object as? NSWindow === w else { return }
        let seen = w.occlusionState.contains(.visible)
        if seen != model.visible { model.visible = seen }
    }

    private func ring(_ f: Double) -> NSImage {
        let img = NSImage(size: NSSize(width: 17, height: 17), flipped: false) { r in
            let c = NSPoint(x: r.midX, y: r.midY)
            for (alpha, part) in [(0.3, 1.0), (1.0, f)] {
                let p = NSBezierPath()
                p.appendArc(withCenter: c, radius: 6.25, startAngle: 90, endAngle: 90 - 360 * min(part, 0.9999), clockwise: true)
                p.lineWidth = 3
                NSColor.black.withAlphaComponent(alpha).setStroke(); p.stroke()
            }
            return true
        }
        img.isTemplate = true
        return img
    }
}

@main enum Main {
    @MainActor static func main() {
        let args = CommandLine.arguments
        if args.contains("--stats") { return printStats() }
        if args.contains("--scan") { return printScan() }
        if args.contains("--free") { return print("Freed \(bytes(Memory.freeUp(), memory: true))") }
        let app = NSApplication.shared
        if let i = args.firstIndex(of: "--icon"), args.count > i + 1 { return writeIcon(args[i + 1]) }
        if let i = args.firstIndex(of: "--snapshot"), args.count > i + 1 { return snapshot(args[i + 1]) }
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        withExtendedLifetime(delegate) { app.run() }
    }

    static func printStats() {
        var cpu = CPU(), procs = Processes()
        cpu.sample(); _ = procs.sample(); sleep(1); cpu.sample()
        let m = Memory.read(), d = Disk.read()
        func gb(_ n: Int64) -> String { bytes(n, memory: true) }
        print("Memory  \(Int(m.fraction * 100))%  \(gb(m.used)) of \(gb(m.total))  app \(gb(m.app))  wired \(gb(m.wired))  compressed \(gb(m.compressed))  cached \(gb(m.cached))  free \(gb(m.free))  swap \(gb(m.swapUsed))")
        print("CPU     \(Int(cpu.total * 100))%  cores " + cpu.cores.map { "\(Int($0 * 100))%" }.joined(separator: " "))
        print("Disk    \(Int(d.fraction * 100))%  free \(bytes(d.free)) of \(bytes(d.total))")
        for a in procs.sample().sorted(by: { $0.memory > $1.memory }).prefix(8) {
            print("  \(gb(a.memory))\t\(Int(a.cpu * 100))%\t\(a.name) (\(a.pids.count))")
        }
    }

    /// Read-only: lists what the app would show, removes nothing.
    static func printScan() {
        func show(_ c: Category, _ items: [Item], _ start: Date) {
            print(String(format: "%@  %@  %d items  (%.1fs)", c.rawValue, bytes(items.reduce(0) { $0 + $1.size }), items.count, Date().timeIntervalSince(start)))
            for i in items.prefix(5) { print("  \(bytes(i.size))\t\(i.name)\t\(i.detail)") }
        }
        var t = Date(); show(.junk, Scanner.junk(), t)
        t = Date(); show(.apps, Scanner.applications(), t)
        t = Date(); let files = Scanner.userFiles(); show(.large, Scanner.large(files), t)
        t = Date(); show(.duplicates, Scanner.duplicates(files), t)
    }

    static func writePNG(_ rep: NSBitmapImageRep, _ path: String) {
        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
    }

    @MainActor static func snapshot(_ path: String) {
        let m = Model()
        m.cpu.sample(); m.visible = true; usleep(500_000); m.tick()
        m.items = [.junk: Scanner.junk(), .apps: Scanner.applications()]
        let v = NSHostingView(rootView: Panel(m: m).background(Color(nsColor: .windowBackgroundColor)))
        let w = NSWindow(contentRect: NSRect(origin: .zero, size: v.fittingSize), styleMask: .borderless, backing: .buffered, defer: false)
        w.appearance = NSAppearance(named: .darkAqua)
        w.contentView = v
        RunLoop.main.run(until: Date().addingTimeInterval(1))
        guard let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { return }
        v.cacheDisplay(in: v.bounds, to: rep)
        writePNG(rep, path)
    }

    static func writeIcon(_ path: String) {
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 1024, pixelsHigh: 1024, bitsPerSample: 8, samplesPerPixel: 4,
                                   hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        // Apple's icon grid: an 824 point rounded tile with a soft shadow, inside 1024.
        let tile = NSRect(x: 100, y: 100, width: 824, height: 824)
        let shape = NSBezierPath(cgPath: RoundedRectangle(cornerRadius: 185, style: .continuous).path(in: tile).cgPath)
        NSGraphicsContext.saveGraphicsState()
        let shadow = NSShadow()
        shadow.shadowColor = .black.withAlphaComponent(0.3); shadow.shadowBlurRadius = 24; shadow.shadowOffset = NSSize(width: 0, height: -10)
        shadow.set(); NSColor.black.setFill(); shape.fill()
        NSGraphicsContext.restoreGraphicsState()
        NSGraphicsContext.saveGraphicsState()
        shape.addClip()
        NSImage(contentsOf: Bundle.main.url(forResource: "raccoon", withExtension: "jpg")!)?.draw(in: tile)
        NSGraphicsContext.restoreGraphicsState()
        NSGraphicsContext.current?.flushGraphics()
        writePNG(rep, path)
    }
}
