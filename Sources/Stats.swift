import AppKit
import Darwin
import SwiftUI

// Live numbers straight from the kernel: the same sources htop, df and Activity Monitor use.

struct Memory {
    var total: Int64 = 1, app: Int64 = 0, wired: Int64 = 0, compressed: Int64 = 0, cached: Int64 = 0, free: Int64 = 0
    var swapUsed: Int64 = 0, swapouts: UInt64 = 0
    var used: Int64 { app + wired + compressed }
    var fraction: Double { Double(used) / Double(total) }

    static func read() -> Memory {
        var vm = vm_statistics64()
        var n = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.size / MemoryLayout<integer_t>.size)
        let ok = withUnsafeMutablePointer(to: &vm) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(n)) { host_statistics64(host, HOST_VM_INFO64, $0, &n) }
        }
        var m = Memory()
        m.total = Int64(ProcessInfo.processInfo.physicalMemory)
        guard ok == KERN_SUCCESS else { return m }
        let page = Int64(vm_kernel_page_size)
        let purgeable = Int64(vm.purgeable_count)
        m.app = max(0, Int64(vm.internal_page_count) - purgeable) * page
        m.wired = Int64(vm.wire_count) * page
        m.compressed = Int64(vm.compressor_page_count) * page
        m.cached = (Int64(vm.external_page_count) + purgeable) * page
        m.free = max(0, Int64(vm.free_count) - Int64(vm.speculative_count)) * page
        m.swapouts = vm.swapouts
        var swap = xsw_usage(), size = MemoryLayout<xsw_usage>.size
        if sysctlbyname("vm.swapusage", &swap, &size, nil, 0) == 0 { m.swapUsed = Int64(swap.xsu_used) }
        return m
    }

    /// 1 normal, 2 warning, 4 critical
    static var pressure: Int32 {
        var v: Int32 = 1, size = 4
        sysctlbyname("kern.memorystatus_vm_pressure_level", &v, &size, nil, 0)
        return v
    }

    /// Briefly asks for memory so macOS drops file caches and purgeable data, then gives it all back.
    /// Stops early if the system goes critical, starts swapping, or takes too long. Returns bytes gained.
    static func freeUp() -> Int64 {
        let before = read(), page = Int(vm_kernel_page_size), chunk = 128 << 20
        let target = Int(before.free + before.cached * 9 / 10)
        let deadline = Date().addingTimeInterval(10)
        var blocks: [UnsafeMutableRawPointer] = []
        while blocks.count * chunk < target, Date() < deadline {
            guard pressure < 4, read().swapouts <= before.swapouts + 2048,
                  let p = mmap(nil, chunk, PROT_READ | PROT_WRITE, MAP_ANON | MAP_PRIVATE, -1, 0), p != MAP_FAILED
            else { break }
            for offset in stride(from: 0, to: chunk, by: page) { p.storeBytes(of: 1, toByteOffset: offset, as: UInt8.self) }
            blocks.append(p)
        }
        blocks.forEach { munmap($0, chunk) }
        usleep(800_000)       // the kernel needs a moment to put the pages back on the free list
        return max(0, read().free - before.free)
    }
}

let host = mach_host_self()

/// Per-core load between two calls to `sample`.
struct CPU {
    private var last: [UInt32] = []
    private(set) var cores: [Double] = []
    var total: Double { cores.isEmpty ? 0 : cores.reduce(0, +) / Double(cores.count) }

    mutating func sample() {
        var count: natural_t = 0, info: processor_info_array_t?, n: mach_msg_type_number_t = 0
        guard host_processor_info(host, PROCESSOR_CPU_LOAD_INFO, &count, &info, &n) == KERN_SUCCESS, let info else { return }
        let now = (0..<Int(n)).map { UInt32(bitPattern: info[$0]) }
        vm_deallocate(mach_task_self_, vm_address_t(bitPattern: info), vm_size_t(Int(n) * MemoryLayout<integer_t>.stride))
        if last.count == now.count {
            cores = (0..<Int(count)).map { c in
                let d = (0..<4).map { Double(now[c * 4 + $0] &- last[c * 4 + $0]) }   // user, system, idle, nice
                let all = d.reduce(0, +)
                return all > 0 ? 1 - d[2] / all : 0
            }
        }
        last = now
    }
}

struct Disk {
    var total: Int64 = 1, free: Int64 = 0
    var used: Int64 { total - free }
    var fraction: Double { Double(used) / Double(total) }
    static func read() -> Disk {
        var s = statfs()
        guard statfs("/System/Volumes/Data", &s) == 0 else { return Disk() }
        return Disk(total: Int64(s.f_blocks) * Int64(s.f_bsize), free: Int64(s.f_bavail) * Int64(s.f_bsize))
    }
}

/// One app with all of its helper processes added together.
struct AppUsage: Identifiable {
    let id: String              // bundle path, or executable path for plain processes
    var pids: [pid_t] = [], memory: Int64 = 0, cpu: Double = 0
    var isApp: Bool { id.hasSuffix(".app") }
    var name: String {
        let parts = id.split(separator: "/").map(String.init)
        if isApp { return String(parts.last!.dropLast(4)) }
        // "…/claude/versions/2.1.0" reads better as "claude"
        return parts.last { $0.first?.isNumber == false && $0 != "versions" } ?? id
    }
    var running: NSRunningApplication? {
        guard isApp else { return nil }
        return NSWorkspace.shared.runningApplications.first { $0.bundleURL?.path == id }
    }
}

struct Processes {
    private var last: [pid_t: UInt64] = [:], lastTime: UInt64 = 0
    private var paths: [pid_t: String] = [:]

    /// Processes owned by other users (root daemons) are not readable without sudo, as in htop.
    mutating func sample() -> [AppUsage] {
        var pids = [pid_t](repeating: 0, count: 8192)
        let n = Int(proc_listallpids(&pids, Int32(pids.count * 4)))
        let now = mach_absolute_time(), elapsed = Double(now - lastTime)
        var times: [pid_t: UInt64] = [:], names: [pid_t: String] = [:], apps: [String: AppUsage] = [:]
        for pid in pids.prefix(max(0, n)) where pid > 0 {
            var r = rusage_info_v4()
            let ok = withUnsafeMutablePointer(to: &r) {
                $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V4, $0) }
            }
            guard ok == 0 else { continue }
            let time = r.ri_user_time + r.ri_system_time
            times[pid] = time
            let key = (last[pid] != nil ? paths[pid] : nil) ?? Self.owner(pid)
            names[pid] = key
            var a = apps[key] ?? AppUsage(id: key)
            a.pids.append(pid)
            a.memory += Int64(r.ri_phys_footprint)
            // Both values are in mach ticks, so the ratio needs no conversion.
            if let old = last[pid], time > old, elapsed > 0 { a.cpu += Double(time - old) / elapsed }
            apps[key] = a
        }
        (last, paths, lastTime) = (times, names, now)
        return Array(apps.values)
    }

    private static func owner(_ pid: pid_t) -> String {
        var buf = [CChar](repeating: 0, count: 4096)
        guard proc_pidpath(pid, &buf, 4096) > 0 else { return "pid \(pid)" }
        let path = String(cString: buf)
        // Outermost bundle, so "Foo.app/…/Foo Helper.app/…" counts towards Foo.
        if let r = path.range(of: ".app/") { return String(path[..<r.lowerBound]) + ".app" }
        // Browsers can run from a renamed copy of themselves, so ask the system which app it is.
        return NSRunningApplication(processIdentifier: pid)?.bundleURL?.path ?? path
    }
}

func loadAverage() -> [Double] { var l = [0.0, 0, 0]; getloadavg(&l, 3); return l }

func bytes(_ n: Int64, memory: Bool = false) -> String {
    ByteCountFormatter.string(fromByteCount: n, countStyle: memory ? .memory : .file)
}
func color(_ f: Double) -> Color { f >= 0.85 ? .red : f >= 0.7 ? .orange : .green }
