import SwiftUI
import WidgetKit

// The widget in the macOS widget gallery. It reads the numbers itself, with the same code as the app (Sources/Stats.swift).

struct Stats: TimelineEntry {
    let date = Date()
    var mem = Memory.read(), disk = Disk.read(), cpu = CPU()

    static func now() -> Stats {
        var s = Stats()
        s.cpu.sample(); usleep(300_000); s.cpu.sample()      // load is measured between two readings
        return s
    }
}

struct Provider: TimelineProvider {
    func placeholder(in c: Context) -> Stats { Stats() }
    func getSnapshot(in c: Context, completion: @escaping (Stats) -> Void) { completion(.now()) }
    /// The app asks for new numbers while it runs. Without it, macOS decides when to ask again.
    func getTimeline(in c: Context, completion: @escaping (Timeline<Stats>) -> Void) {
        completion(Timeline(entries: [.now()], policy: .after(Date().addingTimeInterval(300))))
    }
}

struct StatsView: View {
    let s: Stats
    @Environment(\.widgetFamily) private var family
    var body: some View {
        if family == .systemSmall {
            VStack(spacing: 8) {
                ring("Memory", s.mem.fraction, 78, 9, 20)
                HStack { small("CPU", s.cpu.total); Spacer(); small("Disk", s.disk.fraction) }
            }
        } else {
            HStack {
                column("Memory", s.mem.fraction, bytes(s.mem.free, memory: true) + " free")
                column("CPU", s.cpu.total, "\(s.cpu.cores.count) cores")
                column("Disk", s.disk.fraction, bytes(s.disk.free) + " free")
            }
        }
    }
    private func percent(_ f: Double) -> String { "\(Int((f * 100).rounded()))%" }
    private func small(_ name: String, _ f: Double) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(name).font(.caption2).foregroundStyle(.secondary)
            Text(percent(f)).font(.callout.bold().monospacedDigit()).foregroundStyle(color(f))
        }
    }
    private func ring(_ name: String, _ f: Double, _ size: CGFloat, _ line: CGFloat, _ font: CGFloat) -> some View {
        ZStack {
            Circle().stroke(.quaternary, lineWidth: line)
            Circle().trim(from: 0, to: min(max(f, 0), 1)).stroke(color(f), style: StrokeStyle(lineWidth: line, lineCap: .round)).rotationEffect(.degrees(-90))
            VStack(spacing: 0) {
                Text(percent(f)).font(.system(size: font, weight: .bold).monospacedDigit())
                if family == .systemSmall { Text(name).font(.system(size: 9)).foregroundStyle(.secondary) }
            }
        }.frame(width: size, height: size).accessibilityElement(children: .combine)
    }
    private func column(_ name: String, _ f: Double, _ note: String) -> some View {
        VStack(spacing: 3) {
            ring(name, f, 70, 8, 17).padding(.bottom, 4)
            Text(name).font(.callout.bold())
            Text(note).font(.caption2.monospacedDigit()).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.8)
        }.frame(maxWidth: .infinity).accessibilityElement(children: .combine)
    }
}

@main struct StatsWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "stats", provider: Provider()) {
            StatsView(s: $0).containerBackground(Color(nsColor: .windowBackgroundColor), for: .widget)
        }
        .configurationDisplayName("Memory, CPU and Disk")
        .description("What is using your Mac right now.")
        .supportedFamilies([.systemSmall, .systemMedium])
    }
}
