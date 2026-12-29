// Runs the scan and clean code against a throwaway home folder. Start it with ./test.sh
import Foundation

let home = NSHomeDirectory(), fm = FileManager.default
precondition(home.contains("raccooncleaner-test"), "refusing to run outside the test home")
var failures = 0
func check(_ ok: Bool, _ what: String) { print(ok ? "ok    " : "FAIL  ", what); if !ok { failures += 1 } }
func write(_ path: String, _ data: Data) {
    let url = URL(fileURLWithPath: home + "/" + path)
    try! fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try! data.write(to: url)
}
func random(_ n: Int) -> Data { Data((0..<n / 8).flatMap { _ in withUnsafeBytes(of: UInt64.random(in: 0 ... .max), Array.init) }) }
func exists(_ p: String) -> Bool { fm.fileExists(atPath: home + "/" + p) }

let blob = random(3 << 20)
var nearly = blob; nearly[1 << 20] ^= 1                          // same length and edges, different middle
write("a.bin", blob); write("docs/copy.bin", blob); write("docs/nearly.bin", nearly)
write("node_modules/copy.bin", blob); write(".hidden/copy.bin", blob); write("Library/copy.bin", blob)
clonefile(home + "/a.bin", home + "/docs/clone.bin", 0)
link(home + "/a.bin", home + "/docs/hardlink.bin")
write("big.bin", Data(count: 101 << 20))
write("Library/Caches/com.example.app/x/data", random(2 << 20))
write("Library/Caches/com.apple.thing/data", random(2 << 20))
write("keep/precious.txt", Data("keep".utf8))
symlink(home + "/keep", home + "/Library/Caches/com.example.app/link")

let files = Scanner.userFiles()
check(Set(files.map { ($0.path as NSString).lastPathComponent }).isDisjoint(with: ["data"]), "Library is not scanned")
check(!files.contains { $0.path.contains("node_modules") || $0.path.contains(".hidden") }, "node_modules and hidden folders are skipped")
check(Scanner.large(files).map(\.name) == ["big.bin"], "large files")

// a.bin is hard-linked, so give the duplicate search a plain original.
write("b.bin", blob)
let dups = Scanner.duplicates(Scanner.userFiles())
check(dups.contains { $0.name == "copy.bin" }, "finds a real duplicate")
check(!dups.contains { ["nearly.bin", "clone.bin", "hardlink.bin"].contains($0.name) }, "ignores near matches, clones and hard links")

let running = ["com.google.Chrome", "Google Chrome", "ai.perplexity.comet", "Comet"]
check(["com.google.Chrome", "Google", "Comet", "com.google.Chrome.helper"].allSatisfy { Scanner.belongs($0, to: running) }, "recognises caches of running apps")
check(!["com.example.app", "Slack", "com"].contains { Scanner.belongs($0, to: running) }, "does not mistake other caches for them")
let junk = Scanner.junk()
check(junk.contains { $0.name == "com.example.app" && $0.ticked }, "finds app caches")
check(!junk.contains { $0.name.hasPrefix("com.apple.") }, "leaves Apple caches alone")
let r = Scanner.clean(junk.filter(\.ticked), in: .junk)
check(r.done >= 2 << 20 && r.skipped.isEmpty, "cleans junk")
check(exists("Library/Caches/com.example.app") && !exists("Library/Caches/com.example.app/x"), "empties the cache, keeps its folder")
check(exists("keep/precious.txt"), "never follows a symlink out of a cache")
check(exists("Library/Caches/com.apple.thing/data"), "Apple cache still there")

write("docs/copy.bin", random(3 << 20))                          // changed after the scan
let d = Scanner.clean(dups.filter { $0.name == "copy.bin" }, in: .duplicates)
check(d.done == 0 && exists("docs/copy.bin"), "keeps a file that stopped being a duplicate")
exit(failures == 0 ? 0 : 1)
