import AppKit
import ServiceManagement
import SwiftUI

@MainActor final class Model: ObservableObject {
    @Published var mem = Memory.read()
    @Published var cpu = CPU()
    @Published var disk = Disk.read()
    @Published var apps: [AppUsage] = []
    @Published var items: [Category: [Item]] = [:]
    @Published var scanning: String?
    @Published var freeing = false
    @Published var message: String?
    @AppStorage("metric") var metric = "Memory"
    @AppStorage("autoFree") var autoFree = false
    @AppStorage("threshold") var threshold = 85.0
    @AppStorage("sortByCPU") var sortByCPU = false
    var onTick: () -> Void = {}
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
            apps = processes.sample().sorted { sortByCPU ? $0.cpu > $1.cpu : $0.memory > $1.memory }
        } else if metric == "Disk" { disk = .read() }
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

    func scan() {
        guard scanning == nil else { return }
        scanning = "Scanning…"; message = nil
        Task.detached(priority: .userInitiated) {
            let start = Date()
            func set(_ c: Category, _ v: [Item], _ next: String?) async {
                await MainActor.run { self.items[c] = v; self.scanning = next }
            }
            await set(.junk, Scanner.junk(), "Measuring applications…")
            await set(.apps, Scanner.applications(), "Looking for large files…")
            let files = Scanner.userFiles()
            await set(.large, Scanner.large(files), "Comparing duplicates…")
            await set(.duplicates, Scanner.duplicates(files), nil)
            let s = Int(Date().timeIntervalSince(start).rounded())
            await MainActor.run { self.message = String(format: "Scan finished in %02d:%02d", s / 60, s % 60) }
        }
    }

    func size(_ c: Category, ticked: Bool = false) -> Int64 {
        (items[c] ?? []).reduce(0) { $0 + (!ticked || $1.ticked ? $1.size : 0) }
    }
    var tickedSize: Int64 { Category.allCases.reduce(0) { $0 + size($1, ticked: true) } }

    func clean() {
        let picked = Category.allCases.map { c in (c, (items[c] ?? []).filter(\.ticked)) }.filter { !$1.isEmpty }
        let junk = size(.junk, ticked: true), rest = tickedSize - junk
        var text: [String] = []
        if junk > 0 { text.append("\(bytes(junk)) of junk will be deleted for good.") }
        if picked.contains(where: { $0.0 == .junk && $0.1.contains { $0.path.hasSuffix("/.Trash") } }) { text.append("This empties your Trash.") }
        if rest > 0 { text.append("\(bytes(rest)) of apps and files will move to the Trash. Empty it to get the space back.") }
        guard ask("Clean \(bytes(tickedSize))?", text.joined(separator: "\n"), "Clean") else { return }
        scanning = "Cleaning…"
        Task.detached(priority: .userInitiated) {
            var done: Int64 = 0, skipped: [String] = []
            for (c, list) in picked {
                let r = Scanner.clean(list, in: c)
                done += r.done; skipped += r.skipped
                await MainActor.run {
                    // One file can be listed as both large and duplicate.
                    for k in Category.allCases { self.items[k]?.removeAll { r.cleaned.contains($0.path) } }
                }
            }
            let (total, left) = (done, skipped)
            await MainActor.run {
                self.scanning = nil; self.disk = .read()
                self.message = "Cleaned \(bytes(total))" + (left.isEmpty ? "" : ". Skipped \(left.count): " + left.prefix(3).joined(separator: ", "))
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

@MainActor final class AppDelegate: NSObject, NSApplicationDelegate, NSPopoverDelegate {
    let model = Model(), popover = NSPopover()
    var item: NSStatusItem!

    func applicationDidFinishLaunching(_ n: Notification) {
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.button?.action = #selector(toggle)
        item.button?.target = self
        item.button?.imagePosition = .imageLeading
        item.button?.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        popover.behavior = .transient
        popover.delegate = self
        model.onTick = { [unowned self] in
            let f = model.fraction
            item.button?.title = " \(Int((f * 100).rounded()))%"
            item.button?.image = ring(f)
        }
        model.start()
    }

    @objc func toggle() {
        if popover.isShown { return popover.performClose(nil) }
        guard let b = item.button else { return }
        if popover.contentViewController == nil { popover.contentViewController = NSHostingController(rootView: Panel(m: model)) }
        model.visible = true
        popover.show(relativeTo: b.bounds, of: b, preferredEdge: .minY)
        popover.contentViewController?.view.window?.makeKey()
    }
    func popoverDidClose(_ n: Notification) { model.visible = false }
    func applicationShouldHandleReopen(_ s: NSApplication, hasVisibleWindows f: Bool) -> Bool { toggle(); return false }

    private func ring(_ f: Double) -> NSImage {
        let img = NSImage(size: NSSize(width: 15, height: 15), flipped: false) { r in
            let c = NSPoint(x: r.midX, y: r.midY)
            for (alpha, part) in [(0.3, 1.0), (1.0, f)] {
                let p = NSBezierPath()
                p.appendArc(withCenter: c, radius: 5.5, startAngle: 90, endAngle: 90 - 360 * min(part, 0.9999), clockwise: true)
                p.lineWidth = 2.5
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
        drawRaccoon()
        NSGraphicsContext.current?.flushGraphics()
        writePNG(rep, path)
    }

    /// The app icon, drawn in code so the repository holds no image files.
    static func drawRaccoon() {
        func oval(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ c: NSColor, turn: CGFloat = 0) {
            let p = NSBezierPath(ovalIn: NSRect(x: -w / 2, y: -h / 2, width: w, height: h)), t = NSAffineTransform()
            t.translateX(by: x, yBy: y); t.rotate(byDegrees: turn); p.transform(using: t as AffineTransform)
            c.setFill(); p.fill()
        }
        func color(_ hex: Int) -> NSColor {
            NSColor(red: CGFloat(hex >> 16 & 255) / 255, green: CGFloat(hex >> 8 & 255) / 255, blue: CGFloat(hex & 255) / 255, alpha: 1)
        }
        let fur = color(0x8E96A3), dark = color(0x2B2F38), light = color(0xF4F5F7)
        let tile = NSBezierPath(roundedRect: NSRect(x: 100, y: 100, width: 824, height: 824), xRadius: 185, yRadius: 185)
        color(0x7FD6C2).setFill(); tile.fill()
        tile.addClip()
        for side in [-1.0, 1.0] {                               // ears
            oval(512 + side * 205, 690, 200, 230, fur, turn: side * -28)
            oval(512 + side * 205, 685, 110, 140, dark, turn: side * -28)
        }
        oval(512, 500, 620, 500, fur)                           // head
        for side in [-1.0, 1.0] {                               // brows, mask, eyes
            oval(512 + side * 165, 545, 300, 215, light, turn: side * -22)
            oval(512 + side * 160, 505, 270, 185, dark, turn: side * -28)
            oval(512 + side * 135, 520, 92, 100, light)
            oval(512 + side * 130, 516, 62, 72, dark)
            oval(512 + side * 130 + 14, 536, 22, 22, light)
        }
        oval(512, 390, 260, 190, light)                         // snout
        oval(512, 435, 92, 66, dark)
        let smile = NSBezierPath()
        smile.move(to: NSPoint(x: 452, y: 368)); smile.curve(to: NSPoint(x: 512, y: 372), controlPoint1: NSPoint(x: 465, y: 335), controlPoint2: NSPoint(x: 505, y: 335))
        smile.curve(to: NSPoint(x: 572, y: 368), controlPoint1: NSPoint(x: 519, y: 335), controlPoint2: NSPoint(x: 559, y: 335))
        smile.lineWidth = 14; smile.lineCapStyle = .round; dark.setStroke(); smile.stroke()
        oval(512, 130, 700, 170, .white)
        for (x, y, r) in [(235.0, 230.0, 95.0), (330, 175, 120), (450, 200, 85), (560, 165, 110), (690, 200, 100), (795, 225, 90)] {
            oval(x, y, r * 2, r * 2, .white)                    // soap bubbles
            oval(x - r * 0.3, y + r * 0.35, r * 0.4, r * 0.28, color(0xCFF1E9), turn: 35)
        }
    }
}
