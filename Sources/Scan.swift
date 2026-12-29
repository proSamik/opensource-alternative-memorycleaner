import AppKit
import CryptoKit
import Darwin

struct Item: Identifiable {
    var id: String { path }
    let path: String, name: String, detail: String, size: Int64
    var ticked = false
}

enum Category: String, CaseIterable, Identifiable {
    case junk = "Junk Files", duplicates = "Duplicate Files", apps = "Applications", large = "Large & Old Files"
    var id: Self { self }
}

struct File { let path: String, size: Int64, length: Int64, used: Int, links: UInt32 }

/// Parallel directory walk using getattrlistbulk, which returns names and sizes for many files per
/// system call. Never follows symlinks. Gives the size under each root, plus the files `keep` accepts.
func walk(_ roots: [String], descend: @escaping (String) -> Bool = { _ in true },
          keep: @escaping (Int64) -> Bool = { _ in false }) -> (sizes: [Int64], files: [File]) {
    let lock = NSCondition()
    var stack = roots.enumerated().map { ($0.offset, $0.element) }, busy = 0
    var sizes = [Int64](repeating: 0, count: roots.count), files: [File] = []

    DispatchQueue.concurrentPerform(iterations: ProcessInfo.processInfo.activeProcessorCount) { _ in
        var mySizes = [Int64](repeating: 0, count: roots.count), myFiles: [File] = []
        let cap = 256 << 10
        let buf = UnsafeMutableRawPointer.allocate(byteCount: cap, alignment: 16)
        defer {
            buf.deallocate()
            lock.lock()
            for i in sizes.indices { sizes[i] += mySizes[i] }
            files += myFiles
            lock.unlock()
        }
        var want = attrlist()
        want.bitmapcount = UInt16(ATTR_BIT_MAP_COUNT)
        want.commonattr = ATTR_CMN_RETURNED_ATTRS | attrgroup_t(bitPattern: ATTR_CMN_NAME | ATTR_CMN_OBJTYPE
            | ATTR_CMN_MODTIME | ATTR_CMN_ACCTIME | ATTR_CMN_FLAGS) | attrgroup_t(ATTR_CMN_ERROR)
        want.fileattr = attrgroup_t(ATTR_FILE_LINKCOUNT | ATTR_FILE_ALLOCSIZE | ATTR_FILE_DATALENGTH)

        while true {
            lock.lock()
            while stack.isEmpty && busy > 0 { lock.wait() }
            guard let (tag, dir) = stack.popLast() else { lock.broadcast(); lock.unlock(); return }
            busy += 1
            lock.unlock()

            var found: [(Int, String)] = []
            let fd = open(dir, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            if fd >= 0 {
                while true {
                    let n = getattrlistbulk(fd, &want, buf, cap, 0)
                    if n <= 0 { break }
                    var entry = buf
                    for _ in 0..<n {
                        let next = entry + Int(entry.loadUnaligned(as: UInt32.self))
                        defer { entry = next }
                        var p = entry + 4
                        func take<T>(_ t: T.Type) -> T { defer { p += MemoryLayout<T>.size }; return p.loadUnaligned(as: t) }
                        let got = take(attribute_set_t.self)
                        func has(_ bit: Int32) -> Bool { got.commonattr & attrgroup_t(bitPattern: bit) != 0 }
                        if got.commonattr & attrgroup_t(ATTR_CMN_ERROR) != 0, take(UInt32.self) != 0 { continue }
                        guard has(ATTR_CMN_NAME) else { continue }
                        let nameAt = p, ref = take(attrreference_t.self)
                        let type = has(ATTR_CMN_OBJTYPE) ? take(UInt32.self) : 0
                        let mod = has(ATTR_CMN_MODTIME) ? take(timespec.self).tv_sec : 0
                        let acc = has(ATTR_CMN_ACCTIME) ? take(timespec.self).tv_sec : 0
                        let flags = has(ATTR_CMN_FLAGS) ? take(UInt32.self) : 0
                        if flags & UInt32(SF_DATALESS) != 0 { continue }        // iCloud placeholder: uses no space
                        func path() -> String {
                            dir + "/" + String(cString: (nameAt + Int(ref.attr_dataoffset)).assumingMemoryBound(to: CChar.self))
                        }
                        if type == VDIR.rawValue {
                            let d = path()
                            if descend(d) { found.append((tag, d)) }
                        } else if type == VREG.rawValue {
                            let links = got.fileattr & attrgroup_t(ATTR_FILE_LINKCOUNT) != 0 ? take(UInt32.self) : 1
                            let alloc = got.fileattr & attrgroup_t(ATTR_FILE_ALLOCSIZE) != 0 ? take(off_t.self) : 0
                            let length = got.fileattr & attrgroup_t(ATTR_FILE_DATALENGTH) != 0 ? take(off_t.self) : 0
                            mySizes[tag] += alloc / Int64(max(1, links))         // hard links share one copy
                            if keep(alloc) { myFiles.append(File(path: path(), size: alloc, length: length, used: max(mod, acc), links: links)) }
                        }
                    }
                }
                close(fd)
            }
            lock.lock()
            stack += found
            busy -= 1
            lock.broadcast()
            lock.unlock()
        }
    }
    return (sizes, files)
}

enum Scanner {
    static let home = NSHomeDirectory()
    private static let fm = FileManager.default
    private static func children(_ dir: String) -> [String] {
        ((try? fm.contentsOfDirectory(atPath: dir)) ?? []).map { dir + "/" + $0 }
    }
    private static func isDir(_ p: String) -> Bool {
        var s = stat(); return lstat(p, &s) == 0 && s.st_mode & S_IFMT == S_IFDIR
    }
    private static func items(_ rows: [(path: String, name: String, detail: String, ticked: Bool)], min: Int64) -> [Item] {
        let sizes = walk(rows.map(\.path)).sizes
        return zip(rows, sizes).filter { $1 >= min }
            .map { Item(path: $0.path, name: $0.name, detail: $0.detail, size: $1, ticked: $0.ticked) }
            .sorted { $0.size > $1.size }
    }

    /// Only things that apps rebuild by themselves. App caches and logs are ticked; the rest is opt-in.
    static func junk() -> [Item] {
        var rows: [(path: String, name: String, detail: String, ticked: Bool)] = []
        let running = runningNames()
        for (dir, label) in [("Library/Caches", "App cache"), ("Library/Logs", "Logs")] {
            for p in children("\(home)/\(dir)") where isDir(p) {
                let name = (p as NSString).lastPathComponent
                if name.hasPrefix("com.apple.") || name == "CloudKit" || devCaches.contains(name) { continue }
                let open = belongs(name, to: running)
                rows.append((p, name, open ? label + ", quit the app to clean it" : label, !open))
            }
        }
        for (path, name) in [("Library/Developer/Xcode/DerivedData", "Xcode DerivedData"),
                             ("Library/Developer/Xcode/iOS DeviceSupport", "Xcode device support"),
                             ("Library/Developer/CoreSimulator/Caches", "Simulator caches"),
                             (".npm/_cacache", "npm cache"), (".bun/install/cache", "Bun cache"),
                             (".gradle/caches", "Gradle cache"), (".cargo/registry/cache", "Cargo cache")]
            + devCaches.map({ ("Library/Caches/\($0)", $0 + " cache") }) where isDir("\(home)/\(path)") {
            rows.append(("\(home)/\(path)", name, "Developer, downloads again when needed", false))
        }
        rows.append((home + "/.Trash", "Trash", "Empties the Trash for good", false))
        return items(rows, min: 1 << 20)
    }
    private static let devCaches = ["Homebrew", "ms-playwright", "ms-playwright-go", "pip", "Yarn", "pnpm", "go-build", "CocoaPods", "electron"]

    static func applications() -> [Item] {
        let paths = ["/Applications", home + "/Applications"].flatMap(children)
        let bundles = paths.filter { $0.hasSuffix(".app") }
            + paths.filter { !$0.hasSuffix(".app") && isDir($0) }.flatMap(children).filter { $0.hasSuffix(".app") }
        return items(bundles.filter(isDir).map { p in
            let used = NSMetadataItem(url: URL(fileURLWithPath: p))?.value(forAttribute: "kMDItemLastUsedDate") as? Date
            return (p, String((p as NSString).lastPathComponent.dropLast(4)),
                    used.map { "Last used \($0.formatted(date: .abbreviated, time: .omitted))" } ?? "Last use unknown", false)
        }, min: 0)
    }

    private static let packages: Set<String> = ["app", "photoslibrary", "musiclibrary", "tvlibrary", "imovielibrary", "fcpbundle",
        "logicx", "band", "xcodeproj", "xcarchive", "sparsebundle", "utm", "pvm", "vmwarevm", "bundle", "framework"]

    /// Files in the home folder, leaving out Library, hidden folders, dependencies and package innards.
    static func userFiles() -> [File] {
        walk([home], descend: { p in
            let name = (p as NSString).lastPathComponent
            return !name.hasPrefix(".") && name != "node_modules" && p != home + "/Library"
                && !packages.contains((name as NSString).pathExtension.lowercased())
        }, keep: { $0 >= 1 << 20 }).files.filter {
            let name = ($0.path as NSString).lastPathComponent
            return !name.hasPrefix(".") && !name.hasSuffix(".pack")      // .pack is git history
        }
    }

    /// 100 MB or more, or 20 MB or more and untouched for a year.
    static func large(_ files: [File]) -> [Item] {
        let yearAgo = Int(Date().timeIntervalSince1970) - 365 * 86400
        return files.filter { $0.size >= 100 << 20 || ($0.size >= 20 << 20 && $0.used < yearAgo) }
            .sorted { $0.size > $1.size }
            .map { Item(path: $0.path, name: ($0.path as NSString).lastPathComponent,
                        detail: "Last used " + Date(timeIntervalSince1970: Double($0.used)).formatted(date: .abbreviated, time: .omitted),
                        size: $0.size) }
    }

    /// Same length, then same first and last 64 KB, then same SHA-256 of everything.
    static func duplicates(_ files: [File]) -> [Item] {
        var groups = Dictionary(grouping: files.filter { $0.links == 1 }, by: { String($0.length) }).values.filter { $0.count > 1 }
        for full in [false, true] {
            let all = groups.flatMap { $0 }
            var keys = [String?](repeating: nil, count: all.count)
            keys.withUnsafeMutableBufferPointer { out in
                let out = UncheckedBox(out)
                DispatchQueue.concurrentPerform(iterations: all.count) { out.value[$0] = digest(all[$0], full: full) }
            }
            groups = Dictionary(grouping: zip(all, keys).filter { $1 != nil }, by: { $1! }).values
                .filter { $0.count > 1 }.map { $0.map(\.0) }
        }
        return groups.flatMap { group -> [Item] in
            let sorted = group.sorted { ($0.path.count, $0.path) < ($1.path.count, $1.path) }
            return sorted.dropFirst().compactMap {
                let size = privateSize($0.path) ?? $0.size
                guard size >= 1 << 20 else { return nil }
                return Item(path: $0.path, name: ($0.path as NSString).lastPathComponent,
                            detail: "Same as " + (sorted[0].path as NSString).abbreviatingWithTildeInPath, size: size)
            }
        }.sorted { $0.size > $1.size }
    }

    /// Space that deleting this file would really free. APFS clones share blocks, so theirs is close to zero.
    private static func privateSize(_ path: String) -> Int64? {
        var want = attrlist()
        want.bitmapcount = UInt16(ATTR_BIT_MAP_COUNT)
        want.forkattr = attrgroup_t(ATTR_CMNEXT_PRIVATESIZE)
        var out = [UInt8](repeating: 0, count: 16)      // UInt32 length, then off_t
        guard getattrlist(path, &want, &out, out.count, UInt32(FSOPT_NOFOLLOW | FSOPT_ATTR_CMN_EXTENDED)) == 0 else { return nil }
        return out.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 4, as: Int64.self) }
    }

    private static func digest(_ f: File, full: Bool) -> String? {
        let fd = open(f.path, O_RDONLY | O_NOFOLLOW)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        _ = fcntl(fd, F_NOCACHE, 1)     // do not fill the file cache while hashing
        let chunk = full ? 4 << 20 : 64 << 10
        let buf = UnsafeMutableRawPointer.allocate(byteCount: chunk, alignment: 16384)
        defer { buf.deallocate() }
        var hash = SHA256(), at: Int64 = 0
        while at < f.length {
            let n = pread(fd, buf, chunk, at)
            guard n > 0 else { return nil }
            hash.update(bufferPointer: UnsafeRawBufferPointer(start: buf, count: n))
            if full { at += Int64(n) } else { at = at == 0 ? max(Int64(n), f.length - Int64(chunk)) : f.length }
        }
        return "\(f.length)-" + hash.finalize().map { String(format: "%02x", $0) }.joined()
    }

    static func runningNames() -> [String] {
        NSWorkspace.shared.runningApplications.filter { $0.activationPolicy != .prohibited }
            .flatMap { [$0.bundleIdentifier, $0.localizedName].compactMap { $0 } }
    }

    /// Whether a cache folder is used by one of these apps. Folders are named after the bundle ID ("com.google.Chrome"),
    /// a part of it ("Google"), or the app itself ("Comet").
    static func belongs(_ folder: String, to apps: [String]) -> Bool {
        let f = folder.lowercased()
        return apps.contains { app in
            let a = app.lowercased()
            return a == f || f.hasPrefix(a + ".") || a.contains(".") && a.split(separator: ".").dropFirst().contains(Substring(f))
        }
    }

    /// Junk is deleted for good, everything else goes to the Trash. Returns bytes handled and what was skipped.
    static func clean(_ items: [Item], in category: Category, progress: (Item) -> Void = { _ in }) -> (done: Int64, cleaned: Set<String>, skipped: [String]) {
        let running = runningNames()
        let runningPaths = Set(NSWorkspace.shared.runningApplications.compactMap { $0.bundleURL?.path })
        var done: Int64 = 0, cleaned: Set<String> = [], skipped: [String] = []
        for item in items {
            progress(item)
            if category == .junk && belongs(item.name, to: running) || runningPaths.contains(item.path) { skipped.append(item.name + " (running)"); continue }
            do {
                if category == .junk {
                    // Keep the folder itself: some apps do not recreate it.
                    var failed = 0
                    for c in try fm.contentsOfDirectory(atPath: item.path) {
                        do { try fm.removeItem(atPath: item.path + "/" + c) } catch { failed += 1 }
                    }
                    if failed > 0 { skipped.append("\(item.name) (\(failed) items in use or protected)"); continue }
                } else {
                    if category == .duplicates {
                        let original = (String(item.detail.dropFirst("Same as ".count)) as NSString).expandingTildeInPath
                        guard fm.contentsEqual(atPath: original, andPath: item.path) else {
                            skipped.append(item.name + " (no longer a duplicate)"); continue
                        }
                    }
                    try fm.trashItem(at: URL(fileURLWithPath: item.path), resultingItemURL: nil)
                }
                done += item.size
                cleaned.insert(item.path)
            } catch { skipped.append("\(item.name) (\(error.localizedDescription))") }
        }
        return (done, cleaned, skipped)
    }
}

struct UncheckedBox<T>: @unchecked Sendable { let value: T; init(_ v: T) { value = v } }
