#!/bin/bash
# Measures a Mac app: size on disk, launch time and idle memory.
#
#   tools/measure.sh APP [ROUNDS]        ROUNDS is 1 to 50, default 5
#   IDLE_SECONDS=30 tools/measure.sh APP default 10
#
# How each number is taken:
#
# Size on disk  What `du` reports for the bundle, in MB of 1,000,000 bytes, as in Finder.
#
# Launch        Each round asks macOS to open a new copy of the app, as a double click does
#               (NSWorkspace.openApplication), and stops the clock when CGWindowListCopyWindowInfo
#               first lists a window of that app on screen: normal level, not transparent, at least
#               100 by 100 points. It looks about every 4 ms. The window can be listed a moment
#               before its content is drawn. macOS keeps recently used files in memory, so these are
#               warm launches: the first one after a restart or an install takes longer.
#
# Memory        The "physical footprint" of the app and of every process it started, taken with
#               proc_pid_rusage after the last launch has been left alone for IDLE_SECONDS. This is
#               the Memory column of Activity Monitor, in MB of 1,048,576 bytes. Helpers that macOS
#               starts for an app (XPC services, such as web views) are not its children and are
#               not counted.
#
# Model weights are NOT in the memory number of Stapes. Without a running engine there are none.
# With one, llama.blood maps the model file read-only, and macOS does not charge such pages to a
# process, even while the GPU uses them. The script finds mapped GGUF files and prints their size
# on a line of its own. Add it when you compare with an app that copies the weights into memory,
# because there they are part of the memory number.
#
# The app comes to the front in every round. The script quits only the copies it started, and it
# refuses to run while the app is already open. It needs Apple's command line tools (swiftc), and no
# screen recording permission, because it never reads what a window shows.
set -euo pipefail

die() { echo "measure.sh: $*" >&2; exit 1; }

[[ $# -ge 1 && $# -le 2 ]] || die "usage: tools/measure.sh APP [ROUNDS]"
rounds=${2:-5}
idle=${IDLE_SECONDS:-10}
[[ $rounds =~ ^[1-9][0-9]?$ && $rounds -le 50 ]] || die "ROUNDS must be a whole number from 1 to 50"
[[ $idle =~ ^[0-9]{1,4}$ ]] || die "IDLE_SECONDS must be a whole number of seconds"
[[ -f $1/Contents/Info.plist ]] || die "not an app bundle: $1"
app=$(cd "$1" && pwd -P)
command -v swiftc >/dev/null || die "swiftc not found: run xcode-select --install"

work=$(mktemp -d "${TMPDIR:-/tmp}/stapes-measure.XXXXXX")
trap 'rm -rf "$work"' EXIT

cat > "$work/main.swift" <<'SWIFT'
import AppKit

setvbuf(stdout, nil, _IONBF, 0)
let bundle = URL(fileURLWithPath: CommandLine.arguments[1])
let rounds = Int(CommandLine.arguments[2])!
let idle = UInt32(CommandLine.arguments[3])!

/// The copy that is open now. A global, so that Ctrl-C can quit it too.
var openPid: pid_t = 0

func fail(_ message: String) -> Never {
    fputs("measure.sh: \(message)\n", stderr)
    if openPid > 0 { kill(openPid, SIGTERM) }
    exit(1)
}

func path(of pid: pid_t) -> String {
    var buffer = [CChar](repeating: 0, count: 4096)
    return proc_pidpath(pid, &buffer, 4096) > 0 ? String(cString: buffer) : ""
}

func name(of pid: pid_t) -> String { (path(of: pid) as NSString).lastPathComponent }

func isInBundle(_ pid: pid_t) -> Bool { path(of: pid).hasPrefix(bundle.path + "/") }

func allPids() -> [pid_t] {
    var pids = [pid_t](repeating: 0, count: Int(proc_listallpids(nil, 0)) + 64)
    let count = proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.size))
    return pids.prefix(Int(max(0, count))).filter { $0 > 0 }
}

func parent(of pid: pid_t) -> pid_t {
    var info = proc_bsdinfo()
    let size = Int32(MemoryLayout<proc_bsdinfo>.size)
    return proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size ? pid_t(info.pbi_ppid) : 0
}

/// `root` first, then everything it started, directly or not.
func family(of root: pid_t) -> [pid_t] {
    let parents = allPids().map { ($0, parent(of: $0)) }
    var found = [root]
    var next = 0
    while next < found.count {
        found += parents.filter { $0.1 == found[next] }.map { $0.0 }
        next += 1
    }
    return found
}

func footprint(of pid: pid_t) -> UInt64? {
    var usage = rusage_info_v4()
    let status = withUnsafeMutablePointer(to: &usage) {
        $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V4, $0) }
    }
    return status == 0 ? usage.ri_phys_footprint : nil
}

/// Mapped GGUF files by name, with the bytes mapped. A file mapped twice by one process counts once.
func mappedModels(of pid: pid_t) -> [String: UInt64] {
    var found: [String: UInt64] = [:]
    var starts: Set<String> = []
    var address: UInt64 = 0
    var region = proc_regionwithpathinfo()
    let size = Int32(MemoryLayout<proc_regionwithpathinfo>.size)
    while proc_pidinfo(pid, PROC_PIDREGIONPATHINFO, address, &region, size) > 0 {
        let file = withUnsafeBytes(of: &region.prp_vip.vip_path) { String(cString: $0.bindMemory(to: CChar.self).baseAddress!) }
        let info = region.prp_prinfo
        if file.lowercased().hasSuffix(".gguf"), starts.insert("\(file) \(info.pri_offset)").inserted {
            found[(file as NSString).lastPathComponent, default: 0] += info.pri_size
        }
        guard info.pri_address + info.pri_size > address else { break }
        address = info.pri_address + info.pri_size
    }
    return found
}

func windowOwner() -> pid_t? {
    guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[CFString: Any]] else {
        fail("macOS gave no window list: run this from a logged-in desktop session")
    }
    for window in list {
        guard window[kCGWindowLayer] as? Int == 0, window[kCGWindowAlpha] as? Double ?? 0 > 0,
              let bounds = window[kCGWindowBounds] as? [String: Double],
              bounds["Width"] ?? 0 >= 100, bounds["Height"] ?? 0 >= 100,
              let owner = window[kCGWindowOwnerPID] as? pid_t, isInBundle(owner) else { continue }
        return owner
    }
    return nil
}

func waitUntilGone(_ pid: pid_t, seconds: Double) -> Bool {
    let deadline = Date().addingTimeInterval(seconds)
    while kill(pid, 0) == 0 {
        if Date() > deadline { return false }
        usleep(20_000)
    }
    return true
}

func quit(_ app: NSRunningApplication) {
    let pid = app.processIdentifier
    let children = family(of: pid).dropFirst()
    app.terminate()
    if !waitUntilGone(pid, seconds: 5) {
        print("Note           \(name(of: pid)) ignored the request to quit, so it was stopped by signal")
        kill(pid, SIGTERM)
        if !waitUntilGone(pid, seconds: 2) { kill(pid, SIGKILL) }
    }
    openPid = 0
    usleep(500_000)
    for child in children where kill(child, 0) == 0 {
        print("Note           the app left a process running after it quit: \(name(of: child)), process id \(child)")
    }
}

func launch() -> (app: NSRunningApplication, milliseconds: Double) {
    let configuration = NSWorkspace.OpenConfiguration()
    configuration.createsNewApplicationInstance = true
    configuration.addsToRecentItems = false
    var opened: NSRunningApplication?
    var failure: Error?
    let answered = DispatchSemaphore(value: 0)
    let start = DispatchTime.now().uptimeNanoseconds
    NSWorkspace.shared.openApplication(at: bundle, configuration: configuration) { app, error in
        opened = app
        failure = error
        openPid = app?.processIdentifier ?? 0
        answered.signal()
    }
    var owner: pid_t?
    var elapsed = 0.0
    while owner == nil {
        if let failure { fail("macOS could not open the app: \(failure.localizedDescription)") }
        owner = windowOwner()
        elapsed = Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6
        if elapsed > 30_000 { fail("no window appeared within 30 seconds") }
        if owner == nil { usleep(4_000) }
    }
    guard answered.wait(timeout: .now() + 30) == .success, let app = opened else {
        openPid = owner!
        fail("a window appeared, but macOS did not say which process it started")
    }
    return (app, elapsed)
}

func mb(_ bytes: UInt64) -> String { String(format: "%.1f MB", Double(bytes) / 1_048_576) }

for number in [SIGINT, SIGTERM, SIGHUP] {
    signal(number) { _ in
        if openPid > 0 { kill(openPid, SIGTERM) }
        _exit(130)
    }
}

let identifier = Bundle(url: bundle)?.bundleIdentifier
if NSWorkspace.shared.runningApplications.contains(where: { identifier != nil && $0.bundleIdentifier == identifier })
    || allPids().contains(where: isInBundle) {
    fail("\(bundle.lastPathComponent) is already open: quit it first, so that only copies started here are measured")
}

var times: [Double] = []
for round in 1...rounds {
    let (app, milliseconds) = launch()
    times.append(milliseconds)
    if round < rounds {
        usleep(300_000)
        quit(app)
        continue
    }
    let sorted = times.sorted()
    let median = (sorted[(rounds - 1) / 2] + sorted[rounds / 2]) / 2
    print(String(format: "Launch         median %.0f ms, range %.0f to %.0f ms, in order: ", median, sorted[0], sorted[rounds - 1])
        + times.map { String(format: "%.0f", $0) }.joined(separator: " "))

    sleep(idle)
    let pids = family(of: app.processIdentifier)
    guard kill(app.processIdentifier, 0) == 0 else { fail("the app quit by itself before its memory was read") }
    let sizes = pids.map { footprint(of: $0) }
    print("Memory         \(mb(sizes.reduce(0) { $0 + ($1 ?? 0) })) after \(idle) s idle")
    for (pid, size) in zip(pids, sizes) {
        print("                 \(name(of: pid)): \(size.map(mb) ?? "unknown, macOS refused to say")")
    }
    let models = pids.flatMap { pid in mappedModels(of: pid).map { (pid, $0.key, $0.value) } }
    for (pid, file, size) in models {
        print("Model weights  not counted above: \(mb(size)) mapped from \(file) by \(name(of: pid))")
    }
    if models.isEmpty { print("Model weights  none found: no GGUF file is mapped") }
    quit(app)
}
SWIFT
swiftc -O -suppress-warnings -o "$work/measure" "$work/main.swift"

version=$(plutil -extract CFBundleShortVersionString raw -o - "$app/Contents/Info.plist" 2>/dev/null || echo "(no version)")
echo "App            $(basename "$app") $version"
echo "Mac            $(sysctl -n machdep.cpu.brand_string), $(($(sysctl -n hw.memsize) / 1073741824)) GB, macOS $(sw_vers -productVersion)"
echo "Size on disk   $(du -sk "$app" | awk '{ printf "%.1f MB", $1 * 1024 / 1000000 }')"
"$work/measure" "$app" "$rounds" "$idle"
