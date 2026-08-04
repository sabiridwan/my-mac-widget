//
//  SaBiSysWidget.swift
//  A near-transparent floating CPU + RAM widget for macOS, with a process list,
//  minimise/maximise, edge-drag resizing and adjustable transparency.
//
//  Build:  swiftc -O SaBiSysWidget.swift -o SaBiSysWidget
//  Run:    ./SaBiSysWidget
//
//  Or install it so it starts automatically at login:
//          ./install.sh
//
//  Drag the middle to move it, drag any edge or corner to resize it.
//  Double-click or click the chevron to minimise/maximise.
//  Right-click for transparency, sort order and the rest.
//

import AppKit
import Darwin
import IOKit.pwr_mgt

// MARK: - Configuration

enum Config {
    static let size = NSSize(width: 240, height: 308)   // default maximised size
    static let collapsedHeight: CGFloat = 38            // minimised height (width is yours)
    static let minSize = NSSize(width: 224, height: 251)
    static let maxSize = NSSize(width: 560, height: 820)
    static let refreshInterval: TimeInterval = 1.0
    static let processRefreshEvery = 3        // sample the process list every N ticks
    // While minimised the list isn't drawn, but the idle watcher still needs
    // samples — otherwise idle times freeze and everything looks abandoned.
    // Keep this well under a minute: `ps` %CPU is a decaying average over up to
    // a minute of real time, so 15s samples still catch every burst. Sample less
    // often and an app working in short bursts would be seen only in the gaps
    // and reported idle.
    static let collapsedRefreshEvery = 15
    static let maxProcessRows = 28            // enough to fill maxSize.height; draw as many as fit
    static let historyLength = 48
    static let cornerRadius: CGFloat = 14
    static let collapsedCornerRadius: CGFloat = 11
    static let resizeMargin: CGFloat = 6      // how close to an edge counts as a resize grab

    /// How dark the backing scrim is. The widget is see-through at every level —
    /// this only controls how much the desktop shows through the panel itself.
    static let opacityLevels: [(name: String, scrim: CGFloat)] = [
        ("Barely There", 0.04),
        ("Almost Invisible", 0.10),
        ("Faint", 0.18),
        ("Dimmed", 0.32)
    ]
    static let defaultOpacityIndex = 1

    // Keep-awake guardrails. A Mac held awake with the lid shut gets hot and
    // drains, so the toggle always turns itself off eventually.
    static let keepAwakeTimeout: TimeInterval = 8 * 60 * 60   // 8 hours
    static let keepAwakeBatteryFloor = 10                     // percent, on battery only
    static let keepAwakeCheckInterval: TimeInterval = 30
    static let sudoersPath = "/etc/sudoers.d/sabisyswidget"

    // Idle-app watcher. No APP is ever quit automatically — that's always a click.
    static let reclaimScanInterval: TimeInterval = 5 * 60      // scan every 5 minutes
    static let reclaimMemoryFloor: UInt64 = 500 * 1024 * 1024  // 500 MB resident
    static let reclaimIdleAfter: TimeInterval = 5 * 60         // idle for 5 minutes
    // Compared against an app's WHOLE helper family summed together, so an idle
    // Chrome with 15 renderers still lands under this.
    static let reclaimBusyCPU = 4.0
    static let reclaimRenotifyAfter: TimeInterval = 6 * 60 * 60

    // Memory watchdog. "Used" sits at 80%+ on a perfectly healthy Mac, so the
    // percentage alone is only worth a warning; anything is only KILLED when
    // macOS itself reports memory pressure.
    static let memoryHighWater = 0.80
    static let memoryHighSamples = 20            // ~20s at the 1s tick
    static let memoryRearmAfter: TimeInterval = 10 * 60

    /// Shout when a single app family passes this — long before macOS puts up
    /// "your system has run out of application memory".
    static let runawayAppBytes: UInt64 = 15 * 1024 * 1024 * 1024
    static let runawayRearmAfter: TimeInterval = 5 * 60

    /// Playwright keeps its downloaded browsers here. Anchored with slashes so a
    /// source checkout called "ms-playwright" can't match.
    static let testBrowserMarkers = ["/ms-playwright/", "/pw-browsers/"]

    /// Even inside that cache, only these binaries are ever signalled.
    static let testBrowserBinaries: Set<String> = [
        "Chromium", "Google Chrome for Testing", "headless_shell",
        "firefox", "Nightly", "Playwright", "MicrosoftEdge", "msedge"
    ]
    static let toastDuration: TimeInterval = 7

    // Background memory log. Runs whenever the widget runs — no Terminal needed.
    static let logEveryTicks = 30                 // a row every ~30s
    static let logMaxBytes: UInt64 = 5 * 1024 * 1024
}

// MARK: - Theme
//
// The widget floats over whatever happens to be behind it, so text is white with
// a soft dark halo rather than a flat colour on a solid background. That reads on
// a white document, a photo wallpaper or a dark editor without any background.

enum Theme {

    static func text(_ alpha: CGFloat) -> NSColor {
        NSColor(srgbRed: 1, green: 1, blue: 1, alpha: alpha)
    }

    // Every piece of chrome is drawn twice — a dark pass then a light one — so it
    // composites to a visible mid-grey whether the desktop behind is black or white.
    static let barTrackUnder = NSColor.black.withAlphaComponent(0.22)
    static let barTrack = NSColor.white.withAlphaComponent(0.16)
    static let dividerUnder = NSColor.black.withAlphaComponent(0.20)
    static let divider = NSColor.white.withAlphaComponent(0.16)
    static let sparklineBaseUnder = NSColor.black.withAlphaComponent(0.14)
    static let sparklineBase = NSColor.white.withAlphaComponent(0.06)
    static let borderUnder = NSColor.black.withAlphaComponent(0.38)
    static let border = NSColor.white.withAlphaComponent(0.22)
    static let scrim = NSColor.black

    /// Bright enough to stay legible over an arbitrary desktop.
    static func level(_ value: Double) -> NSColor {
        if value < 0.60 { return NSColor(srgbRed: 0.36, green: 0.93, blue: 0.56, alpha: 1) }
        if value < 0.85 { return NSColor(srgbRed: 1.00, green: 0.81, blue: 0.32, alpha: 1) }
        return NSColor(srgbRed: 1.00, green: 0.46, blue: 0.43, alpha: 1)
    }

    /// A halo, not a drop shadow — this is what makes white text readable on a
    /// light background without putting a panel behind it. Shared and immutable:
    /// a shadow is an offscreen blur per string, so don't rebuild it per draw.
    static let halo: NSShadow = {
        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.72)
        shadow.shadowBlurRadius = 3.5
        shadow.shadowOffset = .zero
        return shadow
    }()
}

// MARK: - Overall CPU / memory

/// What macOS itself thinks of the memory situation — the number that actually
/// matters, unlike "used", which is high on every healthy Mac.
enum MemoryPressure: Int32 {
    case normal = 1
    case warning = 2
    case critical = 4
    case unknown = 0

    var isStrained: Bool { self == .warning || self == .critical }
}

struct StatsSample {
    var cpu: Double        // 0.0 ... 1.0
    var memUsed: UInt64    // bytes
    var memTotal: UInt64   // bytes
    var pressure: MemoryPressure = .unknown
}

final class StatsReader {

    private var prevTotalTicks: UInt64 = 0
    private var prevIdleTicks: UInt64 = 0
    private let totalMemory = ProcessInfo.processInfo.physicalMemory
    private let host = mach_host_self()   // cached: re-acquiring it every tick leaks a port right

    func read() -> StatsSample {
        StatsSample(cpu: cpuUsage(),
                    memUsed: memoryUsed(),
                    memTotal: totalMemory,
                    pressure: memoryPressure())
    }

    /// Bytes of swap in use. Swap climbing is the clearest sign that memory
    /// pressure is real rather than macOS just keeping caches warm.
    func swapUsed() -> UInt64 {
        var usage = xsw_usage()
        var size = MemoryLayout<xsw_usage>.size
        guard sysctlbyname("vm.swapusage", &usage, &size, nil, 0) == 0 else { return 0 }
        return usage.xsu_used
    }

    /// kern.memorystatus_vm_pressure_level: 1 normal, 2 warning, 4 critical.
    private func memoryPressure() -> MemoryPressure {
        var level: Int32 = 0
        var size = MemoryLayout<Int32>.size
        guard sysctlbyname("kern.memorystatus_vm_pressure_level", &level, &size, nil, 0) == 0 else {
            return .unknown
        }
        return MemoryPressure(rawValue: level) ?? .unknown
    }

    /// Overall CPU load, from the delta in kernel tick counters since the last call.
    private func cpuUsage() -> Double {
        var info = host_cpu_load_info_data_t()
        var count = mach_msg_type_number_t(
            MemoryLayout<host_cpu_load_info_data_t>.size / MemoryLayout<integer_t>.size
        )

        let result = withUnsafeMutablePointer(to: &info) { pointer -> kern_return_t in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { raw in
                host_statistics(host, host_flavor_t(HOST_CPU_LOAD_INFO), raw, &count)
            }
        }
        guard result == KERN_SUCCESS else { return 0 }

        let user   = UInt64(info.cpu_ticks.0)   // CPU_STATE_USER
        let system = UInt64(info.cpu_ticks.1)   // CPU_STATE_SYSTEM
        let idle   = UInt64(info.cpu_ticks.2)   // CPU_STATE_IDLE
        let nice   = UInt64(info.cpu_ticks.3)   // CPU_STATE_NICE
        let total  = user + system + idle + nice

        defer {
            prevTotalTicks = total
            prevIdleTicks = idle
        }

        guard prevTotalTicks > 0, total > prevTotalTicks, idle >= prevIdleTicks else { return 0 }
        let deltaTotal = Double(total - prevTotalTicks)
        let deltaIdle = Double(idle - prevIdleTicks)
        guard deltaTotal > 0 else { return 0 }
        return max(0, min(1, (deltaTotal - deltaIdle) / deltaTotal))
    }

    /// "Memory Used" the way Activity Monitor reports it:
    /// app memory (internal - purgeable) + wired + compressed.
    private func memoryUsed() -> UInt64 {
        var stats = vm_statistics64_data_t()
        var count = mach_msg_type_number_t(
            MemoryLayout<vm_statistics64_data_t>.size / MemoryLayout<integer_t>.size
        )

        let result = withUnsafeMutablePointer(to: &stats) { pointer -> kern_return_t in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { raw in
                host_statistics64(host, host_flavor_t(HOST_VM_INFO64), raw, &count)
            }
        }
        guard result == KERN_SUCCESS else { return 0 }

        let pageSize = UInt64(vm_kernel_page_size)
        let internalPages = UInt64(stats.internal_page_count)
        let purgeablePages = UInt64(stats.purgeable_count)
        let appPages = internalPages > purgeablePages ? internalPages - purgeablePages : 0
        let usedPages = appPages + UInt64(stats.wire_count) + UInt64(stats.compressor_page_count)
        return usedPages * pageSize
    }
}

// MARK: - Per-process usage

struct ProcessEntry {
    var name: String
    var cpu: Double            // percent of ONE core, so this can exceed 100
    var memory: UInt64         // resident bytes
    var pids: [Int32] = []     // every pid folded into this entry
    var ownedByUser = true     // false if any pid belongs to another user or root
}

enum ProcessSort {
    case cpu
    case memory
}

/// A leaked Playwright browser: its binary lives in Playwright's own download
/// cache and its parent is gone, so nothing is driving it and nobody's data is
/// inside it. This is the known "orphaned headless Chrome after the MCP stdio
/// transport closes" leak.
struct StrayBrowser {
    var pid: Int32
    var memory: UInt64
    var path: String
}

struct ProcessSnapshot {
    var entries: [ProcessEntry]
    var strayBrowsers: [StrayBrowser]
}

/// Reads the process table by shelling out to `ps`, which needs no special
/// entitlements or permissions (asking the kernel directly about other
/// processes would require root).
final class ProcessSampler {

    private var inFlight = false

    /// Calls `completion` on the main queue. Returns false — without calling
    /// `completion` — if a sample is already in flight.
    @discardableResult
    func refresh(completion: @escaping (ProcessSnapshot) -> Void) -> Bool {
        dispatchPrecondition(condition: .onQueue(.main))
        guard !inFlight else { return false }
        inFlight = true
        DispatchQueue.global(qos: .utility).async {
            let snapshot = ProcessSampler.sample()
            DispatchQueue.main.async { [weak self] in
                self?.inFlight = false
                completion(snapshot)
            }
        }
        return true
    }

    private static func sample() -> ProcessSnapshot {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/bin/ps")
        task.arguments = ["-Ao", "pid=,ppid=,uid=,pcpu=,rss=,comm="]

        let pipe = Pipe()
        task.standardOutput = pipe
        task.standardError = FileHandle.nullDevice

        do { try task.run() } catch { return ProcessSnapshot(entries: [], strayBrowsers: []) }
        // Read before waiting, or a full pipe buffer would deadlock the child.
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        task.waitUntilExit()

        guard let text = String(data: data, encoding: .utf8) else {
            return ProcessSnapshot(entries: [], strayBrowsers: [])
        }

        let me = getuid()
        var totals: [String: (cpu: Double, memory: UInt64, pids: [Int32], owned: Bool)] = [:]
        var strays: [StrayBrowser] = []

        for line in text.split(separator: "\n") {
            // maxSplits: 5 keeps the executable path intact, spaces and all.
            let fields = line.split(separator: " ", maxSplits: 5, omittingEmptySubsequences: true)
            // ps prints uid with %u, so `nobody` arrives as 4294967294 — parse
            // wide and truncate, or those rows would vanish from the totals.
            guard fields.count >= 6,
                  let pid = Int32(fields[0]),
                  let ppid = Int32(fields[1]),
                  let rawUID = Int64(fields[2]),
                  let cpu = Double(fields[3]),
                  let residentKB = UInt64(fields[4]) else { continue }
            let uid = uid_t(truncatingIfNeeded: rawUID)
            let path = String(fields[5])

            // Orphaned Playwright browser: parent gone, binary in Playwright's
            // own cache. Safe to kill — no user data lives there.
            if uid == me, ppid == 1,
               Config.testBrowserBinaries.contains((path as NSString).lastPathComponent),
               Config.testBrowserMarkers.contains(where: { path.contains($0) }) {
                strays.append(StrayBrowser(pid: pid, memory: residentKB * 1024, path: path))
            }

            let name = displayName(for: path)
            var running = totals[name] ?? (cpu: 0, memory: 0, pids: [], owned: true)
            running.cpu += cpu
            running.memory += residentKB * 1024
            running.pids.append(pid)
            if uid != me { running.owned = false }
            totals[name] = running
        }

        let entries = totals.map {
            ProcessEntry(name: $0.key,
                         cpu: $0.value.cpu,
                         memory: $0.value.memory,
                         pids: $0.value.pids,
                         ownedByUser: $0.value.owned)
        }
        return ProcessSnapshot(entries: entries, strayBrowsers: strays)
    }

    private static let helperMarkers = [" Helper", " (Renderer)", " (GPU)", " (Plugin)"]

    /// Turn an executable path into something readable.
    ///
    /// The OUTERMOST .app bundle in the path is the real application, so
    ///   /Applications/Visual Studio Code.app/Contents/Frameworks/Code Helper (Renderer).app/…
    /// becomes "Visual Studio Code". That folds every helper into its parent for
    /// free, and avoids the trap where an app's main binary has a different name
    /// from the app — VS Code's is literally called "Electron", so matching on the
    /// binary alone splits one app across two rows.
    private static func displayName(for path: String) -> String {
        if let bundle = path.range(of: ".app/") {
            let name = (String(path[path.startIndex..<bundle.lowerBound]) as NSString).lastPathComponent
            if !name.isEmpty { return name }
        }

        var name = (path as NSString).lastPathComponent
        if name.hasSuffix(".app") { name = String(name.dropLast(4)) }
        // `ps` wraps the name in parentheses when it can't read a process's argv.
        if name.hasPrefix("("), name.hasSuffix(")"), name.count > 2 {
            name = String(name.dropFirst().dropLast())
        }
        for marker in helperMarkers {
            if let range = name.range(of: marker) {
                name = String(name[name.startIndex..<range.lowerBound])
            }
        }
        name = name.trimmingCharacters(in: .whitespaces)
        return name.isEmpty ? "unknown" : name
    }
}

// MARK: - Memory log
//
// Writes a TSV row every ~30 seconds for as long as the widget is running, plus
// an extra marked row whenever something notable happens (a runaway app, the
// pressure watchdog firing, browsers killed). No Terminal, no separate process:
// if the widget is up, the log is being written.

final class MemoryLogger {

    private let directory: URL
    private let fileURL: URL
    private var handle: FileHandle?

    private var enabled = true

    var isEnabled: Bool {
        get { enabled }
        set {
            guard newValue != enabled else { return }
            enabled = newValue
            // Routed through writeEvent, not event(): by now `enabled` is already
            // false, so the guarded path would swallow the "paused" row.
            if enabled { writeEvent("logging resumed") } else { writeEvent("logging paused"); close() }
        }
    }

    /// Restore the saved setting at launch without writing a paused/resumed row.
    func restore(enabled value: Bool) { enabled = value }

    var logURL: URL { fileURL }

    private static let header = "time\tcpu%\tmem%\tused\tswap\tpressure\tstrays\ttop5\tnote"

    init() {
        let base = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library")
        directory = base.appendingPathComponent("Logs/SaBiSysWidget", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        fileURL = directory.appendingPathComponent("memory-log.tsv")
    }

    deinit { close() }

    // MARK: Writing

    func record(sample: StatsSample, swap: UInt64, entries: [ProcessEntry],
                strays: Int, note: String = "") {
        guard enabled else { return }

        let memFraction = Double(sample.memUsed) / Double(max(sample.memTotal, 1))
        let top = entries.sorted { $0.memory > $1.memory }.prefix(5)
            .map { "\($0.name)=\(MemoryLogger.gb($0.memory))" }
            .joined(separator: " ")

        let row = [
            MemoryLogger.timestamp(),
            String(format: "%.0f", sample.cpu * 100),
            String(format: "%.0f", memFraction * 100),
            MemoryLogger.gb(sample.memUsed),
            MemoryLogger.gb(swap),
            MemoryLogger.pressureName(sample.pressure),
            "\(strays)",
            top,
            note
        ].joined(separator: "\t")

        write(row)
    }

    /// A standalone marked row, for things that happen between samples.
    func event(_ note: String) {
        guard enabled else { return }
        writeEvent(note)
    }

    private func writeEvent(_ note: String) {
        write([MemoryLogger.timestamp(), "", "", "", "", "", "", "", note].joined(separator: "\t"))
    }

    private func write(_ line: String) {
        // A handle whose file was deleted underneath us keeps accepting writes
        // into an unlinked inode — silently, forever. Re-check the path.
        if handle != nil, !FileManager.default.fileExists(atPath: fileURL.path) { close() }
        if handle == nil { open() }
        guard let handle = handle, let data = (line + "\n").data(using: .utf8) else { return }
        try? handle.write(contentsOf: data)
        rotateIfNeeded()
    }

    // MARK: File handling

    private func open() {
        let manager = FileManager.default
        if !manager.fileExists(atPath: fileURL.path) {
            try? (MemoryLogger.header + "\n").write(to: fileURL, atomically: true, encoding: .utf8)
        }
        handle = try? FileHandle(forWritingTo: fileURL)
        _ = try? handle?.seekToEnd()
    }

    private func close() {
        try? handle?.close()
        handle = nil
    }

    /// Keep one previous generation, so the log can't grow without bound.
    private func rotateIfNeeded() {
        guard let size = try? FileManager.default.attributesOfItem(atPath: fileURL.path)[.size] as? UInt64,
              size > Config.logMaxBytes else { return }
        close()
        let previous = directory.appendingPathComponent("memory-log.previous.tsv")
        try? FileManager.default.removeItem(at: previous)
        try? FileManager.default.moveItem(at: fileURL, to: previous)
    }

    // MARK: Formatting

    /// Cached and POSIX-locked: a locale-dependent formatter could write a
    /// non-Gregorian year or non-ASCII digits into a log meant to be greppable.
    private static let stampFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return formatter
    }()

    private static func timestamp() -> String {
        stampFormatter.string(from: Date())
    }

    private static func gb(_ bytes: UInt64) -> String {
        String(format: "%.2f", Double(bytes) / (1024 * 1024 * 1024))
    }

    private static func pressureName(_ pressure: MemoryPressure) -> String {
        switch pressure {
        case .normal:   return "normal"
        case .warning:  return "warning"
        case .critical: return "critical"
        case .unknown:  return "?"
        }
    }
}

// MARK: - Idle-app watcher
//
// macOS reclaims inactive and compressed memory by itself, so "freeing RAM" is
// mostly a myth. What IS worth surfacing is an app you've forgotten about that's
// sitting on a lot of memory doing nothing. Because the widget already samples
// every process every few seconds, it can measure how long something has really
// been idle — which a one-shot script could never do.
//
// Quitting an app is always a deliberate click. The one exception anywhere in
// this file is orphaned Playwright browsers under real memory pressure — see
// StrayCleaner, which is deliberately narrow about what qualifies.

struct ReclaimCandidate {
    var name: String
    var memory: UInt64
    var idleFor: TimeInterval
    var pids: [Int32]
}

final class IdleWatcher {

    private struct Activity {
        /// systemUptime, NOT Date() — uptime stops while the Mac is asleep, so a
        /// laptop closed overnight doesn't wake up thinking everything idled 9h.
        var lastBusy: TimeInterval
        var memory: UInt64
        var pids: [Int32]
        var owned: Bool
    }

    private var table: [String: Activity] = [:]

    /// Never offer to quit these, even though they're user-owned: the desktop
    /// would break, or you'd kill the terminal you're working in.
    private static let denyList: Set<String> = [
        "Finder", "Dock", "WindowServer", "loginwindow", "launchd", "kernel_task",
        "SystemUIServer", "ControlCenter", "NotificationCenter", "Spotlight",
        "Terminal", "iTerm", "iTerm2", "Warp", "Ghostty", "Alacritty", "kitty", "WezTerm",
        "Hyper", "Tabby", "SaBiSysWidget",
        // Bundle-derived names: Docker.app ships "Docker Desktop", VirtualBox.app
        // ships "VirtualBoxVM", and Simulator lives inside Xcode.app.
        "Docker", "Docker Desktop", "Parallels Desktop", "UTM",
        "VirtualBox", "VirtualBoxVM", "Simulator", "Xcode",
        "coreaudiod", "mds", "mds_stores", "mdworker", "mdworker_shared",
        "backupd", "fseventsd"
    ]

    /// Feed this the FULL process list, not the trimmed top-N — an idle app sits
    /// at 0% CPU and would never appear in a CPU-ranked list.
    func observe(_ entries: [ProcessEntry]) {
        let now = ProcessInfo.processInfo.systemUptime
        var seen = Set<String>()

        for entry in entries {
            seen.insert(entry.name)
            var activity = table[entry.name]
                ?? Activity(lastBusy: now, memory: entry.memory, pids: entry.pids, owned: entry.ownedByUser)
            if entry.cpu >= Config.reclaimBusyCPU { activity.lastBusy = now }
            activity.memory = entry.memory
            activity.pids = entry.pids
            activity.owned = entry.ownedByUser
            table[entry.name] = activity
        }

        table = table.filter { seen.contains($0.key) }   // forget anything that quit
    }

    /// Called when the Mac wakes. Uptime doesn't advance during sleep so the
    /// stamps survive intact — but a Mac that slept for a week hasn't been
    /// observed for a week either, so restart the clock rather than report
    /// fiction. Sampling itself never pauses, minimised or not.
    func resetBaseline() {
        let now = ProcessInfo.processInfo.systemUptime
        for key in table.keys { table[key]?.lastBusy = now }
    }

    func candidates() -> [ReclaimCandidate] {
        let now = ProcessInfo.processInfo.systemUptime
        return table.compactMap { name, activity -> ReclaimCandidate? in
            guard activity.owned,
                  !IdleWatcher.denyList.contains(name),
                  activity.memory >= Config.reclaimMemoryFloor else { return nil }
            let idle = now - activity.lastBusy
            guard idle >= Config.reclaimIdleAfter else { return nil }
            return ReclaimCandidate(name: name, memory: activity.memory, idleFor: idle, pids: activity.pids)
        }
        .sorted { $0.memory > $1.memory }
    }
}

enum StrayCleaner {

    /// SIGTERM, then SIGKILL anything still alive a moment later. Fine for a
    /// leaked headless browser: there's no document to save and no parent left
    /// to notice.
    static func clear(_ strays: [StrayBrowser]) {
        for stray in strays { kill(stray.pid, SIGTERM) }

        let pids = strays.map { $0.pid }
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
            for pid in pids where kill(pid, 0) == 0 { kill(pid, SIGKILL) }
        }
    }
}

enum Reclaimer {

    /// Graceful only. `terminate()` is the same as pressing Cmd-Q, so an app can
    /// prompt about unsaved work; SIGTERM is the fallback for non-GUI processes.
    /// Nothing here ever sends SIGKILL.
    static func quit(_ candidate: ReclaimCandidate) {
        let apps = NSWorkspace.shared.runningApplications

        // pid match first: matching on name alone could hit a different app whose
        // display name happens to equal this binary's basename.
        // Prefer the app that matches BOTH pid and name: with helpers folded into
        // the outermost bundle, an "Xcode" entry's pids include Simulator, and a
        // pid-only match could quit the wrong one.
        if let exact = apps.first(where: {
            candidate.pids.contains($0.processIdentifier) && $0.localizedName == candidate.name
        }) {
            exact.terminate()
            return
        }
        if let byPID = apps.first(where: { candidate.pids.contains($0.processIdentifier) }) {
            byPID.terminate()
            return
        }
        if let byName = apps.first(where: { $0.localizedName == candidate.name }) {
            byName.terminate()
        }
        // Deliberately NO SIGTERM fallback. candidate.pids can be helper
        // processes of a still-running parent — SIGTERMing Safari's WebContent
        // pids would kill every open tab while Safari stays up — and a pid
        // sampled up to a scan interval ago may have been recycled since.
    }
}

// MARK: - Toast
//
// A short-lived panel that appears next to the widget. Notification Center needs
// a signed, bundled app to be reliable, and this widget is neither, so it draws
// its own notice instead.

final class ToastView: NSView {

    var lines: [String] = []
    var onClick: (() -> Void)?

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        onClick?()
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.black.withAlphaComponent(0.62).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 11, yRadius: 11).fill()

        let outline = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5),
                                   xRadius: 10.5, yRadius: 10.5)
        outline.lineWidth = 1
        NSColor.white.withAlphaComponent(0.22).setStroke()
        outline.stroke()

        var y: CGFloat = 12
        for (index, line) in lines.enumerated() {
            let isTitle = index == 0
            NSAttributedString(string: line, attributes: [
                .font: NSFont.systemFont(ofSize: isTitle ? 12 : 11,
                                         weight: isTitle ? .semibold : .regular),
                .foregroundColor: isTitle
                    ? NSColor(srgbRed: 1.0, green: 0.82, blue: 0.35, alpha: 1)
                    : Theme.text(0.88),
                .shadow: Theme.halo
            ]).draw(at: NSPoint(x: 14, y: y))
            y += isTitle ? 20 : 16
        }
    }

    static func height(for lines: [String]) -> CGFloat {
        guard !lines.isEmpty else { return 0 }
        return 12 + 20 + CGFloat(max(0, lines.count - 1)) * 16 + 12
    }
}

final class Toast {

    private var panel: NSPanel?
    private var dismissTimer: Timer?

    func show(_ lines: [String], anchoredTo anchor: NSRect, onClick: (() -> Void)? = nil) {
        dismiss()
        guard !lines.isEmpty else { return }

        let size = NSSize(width: max(230, anchor.width), height: ToastView.height(for: lines))
        let panel = NSPanel(contentRect: NSRect(origin: .zero, size: size),
                            styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered,
                            defer: false)
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary]

        let view = ToastView(frame: NSRect(origin: .zero, size: size))
        view.lines = lines
        view.onClick = { [weak self] in
            onClick?()
            self?.dismiss()
        }
        panel.contentView = view

        // Below the widget if it fits, otherwise above it.
        var origin = NSPoint(x: anchor.minX, y: anchor.minY - size.height - 8)
        if let visible = (NSScreen.screens.first { $0.frame.intersects(anchor) } ?? NSScreen.main)?.visibleFrame {
            if origin.y < visible.minY { origin.y = anchor.maxY + 8 }
            origin.y = min(max(origin.y, visible.minY), visible.maxY - size.height)
            origin.x = min(max(origin.x, visible.minX), visible.maxX - size.width)
        }
        panel.setFrameOrigin(origin)

        panel.alphaValue = 0
        panel.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.18
            panel.animator().alphaValue = 1
        }

        self.panel = panel

        let timer = Timer(timeInterval: Config.toastDuration, repeats: false) { [weak self] _ in
            self?.dismiss()
        }
        RunLoop.main.add(timer, forMode: .common)
        dismissTimer = timer
    }

    func dismiss() {
        dismissTimer?.invalidate()
        dismissTimer = nil
        guard let panel = panel else { return }
        self.panel = nil
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = 0.2
            panel.animator().alphaValue = 0
        }, completionHandler: {
            panel.orderOut(nil)
        })
    }
}

// MARK: - Keep awake
//
// Two layers, because they do different things:
//
//   1. An IOPMAssertion stops *idle* sleep. No privileges needed, but macOS
//      ignores it when you close the lid — lid-close is a hardware trigger.
//   2. `pmset -a disablesleep 1` sets the kernel's SleepDisabled flag, which is
//      what actually survives a closed lid with no external display and no
//      power adapter. That needs root, so it only works if the narrow sudoers
//      rule from install.sh is present.
//
// Layer 1 is always used; layer 2 is added when available.

final class KeepAwake {

    private(set) var isOn = false
    private(set) var lidClosedActive = false
    private(set) var expiry: Date?

    private var assertionID: IOPMAssertionID = IOPMAssertionID(0)
    private var hasAssertion = false
    private var guardTimer: Timer?
    private var generation = 0        // so a stale async check can't act on a new session

    /// Called after any state change so the UI can refresh.
    var onChange: (() -> Void)?
    /// Called when a guardrail switched it off, or something went wrong.
    var onAutoOff: ((String) -> Void)?

    // MARK: Public

    func toggle() {
        setOn(!isOn)
    }

    func setOn(_ on: Bool) {
        generation += 1

        if on {
            let gotAssertion = takeAssertion()
            lidClosedActive = KeepAwake.hasSudoGrant() ? KeepAwake.setKernelFlag(true) : false

            // If neither layer took hold, don't light the badge and pretend.
            guard gotAssertion || lidClosedActive else {
                onAutoOff?("macOS refused the no-sleep request")
                onChange?()
                return
            }
            if lidClosedActive { KeepAwake.writeMarker(true) }

            expiry = Date().addingTimeInterval(Config.keepAwakeTimeout)
            isOn = true
            startGuard()
        } else {
            releaseAssertion()
            if lidClosedActive {
                // Failing to clear this would leave the Mac unable to sleep even
                // across a reboot, so retry once and verify before letting go.
                var cleared = KeepAwake.setKernelFlag(false)
                if !cleared { cleared = KeepAwake.setKernelFlag(false) }
                if cleared || !KeepAwake.kernelFlagIsSet() {
                    lidClosedActive = false
                    KeepAwake.writeMarker(false)
                } else {
                    // Keep lidClosedActive set so quitting or toggling tries again.
                    onAutoOff?("could not re-enable sleep — run: sudo pmset -a disablesleep 0")
                }
            }
            expiry = nil
            guardTimer?.invalidate()
            guardTimer = nil
            isOn = false
        }
        onChange?()
    }

    /// Time left before the auto-off timer fires, as "7:52".
    func remainingText() -> String? {
        guard let expiry = expiry else { return nil }
        let seconds = Int(max(0, expiry.timeIntervalSinceNow))
        return String(format: "%d:%02d", seconds / 3600, (seconds % 3600) / 60)
    }

    /// If a crash or a hard kill left OUR kernel flag set, clear it at launch so
    /// the Mac can never be stuck permanently awake. The marker file means we
    /// only ever undo a flag this widget set — not one you set yourself.
    func reconcileAtLaunch() {
        guard KeepAwake.markerExists() else { return }
        DispatchQueue.global(qos: .utility).async {
            guard KeepAwake.hasSudoGrant(), KeepAwake.kernelFlagIsSet() else {
                KeepAwake.writeMarker(false)
                return
            }
            if KeepAwake.setKernelFlag(false) { KeepAwake.writeMarker(false) }
        }
    }

    /// Cheap check for the menu — a stat, not a `sudo` spawn.
    static func closedLidAvailable() -> Bool {
        FileManager.default.fileExists(atPath: Config.sudoersPath)
    }

    static var setupCommand: String {
        let user = NSUserName()
        return "sudo sh -c 'echo \"\(user) ALL=(root) NOPASSWD: /usr/bin/pmset -a disablesleep 0, "
            + "/usr/bin/pmset -a disablesleep 1\" > \(Config.sudoersPath) "
            + "&& chmod 440 \(Config.sudoersPath) && visudo -c -f \(Config.sudoersPath)'"
    }

    // MARK: Assertion (layer 1)

    @discardableResult
    private func takeAssertion() -> Bool {
        guard !hasAssertion else { return true }
        var identifier = IOPMAssertionID(0)
        let result = IOPMAssertionCreateWithName(
            kIOPMAssertionTypePreventUserIdleSystemSleep as CFString,
            IOPMAssertionLevel(kIOPMAssertionLevelOn),
            "SaBiSysWidget — keep awake" as CFString,
            &identifier
        )
        guard result == kIOReturnSuccess else { return false }
        assertionID = identifier
        hasAssertion = true
        return true
    }

    private func releaseAssertion() {
        guard hasAssertion else { return }
        IOPMAssertionRelease(assertionID)
        hasAssertion = false
        assertionID = IOPMAssertionID(0)
    }

    // MARK: Kernel flag (layer 2)

    private static func hasSudoGrant() -> Bool {
        // -n never prompts, -l only asks "would this be permitted?".
        run("/usr/bin/sudo", ["-n", "-l", "/usr/bin/pmset", "-a", "disablesleep", "1"]).status == 0
    }

    private static func setKernelFlag(_ on: Bool) -> Bool {
        run("/usr/bin/sudo", ["-n", "/usr/bin/pmset", "-a", "disablesleep", on ? "1" : "0"]).status == 0
    }

    private static func kernelFlagIsSet() -> Bool {
        flag("SleepDisabled", in: run("/usr/bin/pmset", ["-g"]).output) == 1
    }

    // MARK: Guardrails

    private func startGuard() {
        guardTimer?.invalidate()
        let timer = Timer(timeInterval: Config.keepAwakeCheckInterval, repeats: true) { [weak self] _ in
            self?.check()
        }
        RunLoop.main.add(timer, forMode: .common)
        guardTimer = timer
        check()
    }

    private func check() {
        guard isOn else { return }

        if let expiry = expiry, Date() >= expiry {
            autoOff("the 8 hour limit was reached")
            return
        }

        let session = generation
        DispatchQueue.global(qos: .utility).async {
            let battery = KeepAwake.run("/usr/bin/pmset", ["-g", "batt"]).output
            let general = KeepAwake.run("/usr/bin/pmset", ["-g"]).output
            let onAC = battery.contains("'AC Power'")
            let percent = KeepAwake.batteryPercent(in: battery)
            let lowPower = KeepAwake.flag("lowpowermode", in: general) == 1

            DispatchQueue.main.async { [weak self] in
                guard let self = self, self.isOn, self.generation == session else { return }
                if lowPower {
                    self.autoOff("Low Power Mode turned on")
                } else if !onAC, let percent = percent, percent < Config.keepAwakeBatteryFloor {
                    self.autoOff("battery down to \(percent)%")
                }
            }
        }
    }

    private func autoOff(_ reason: String) {
        setOn(false)
        onAutoOff?(reason)
    }

    // MARK: Parsing helpers

    /// Reads a `pmset -g` style "  name<tab>value" line.
    private static func flag(_ name: String, in text: String) -> Int? {
        for line in text.split(separator: "\n") {
            let parts = line.split(whereSeparator: { $0 == " " || $0 == "\t" })
            if parts.count >= 2, parts[0] == name { return Int(parts[1]) }
        }
        return nil
    }

    /// First percentage in `pmset -g batt` output is the charge level.
    private static func batteryPercent(in text: String) -> Int? {
        guard let end = text.firstIndex(of: "%") else { return nil }
        var digits = ""
        var index = end
        while index > text.startIndex {
            index = text.index(before: index)
            guard text[index].isNumber else { break }
            digits.insert(text[index], at: digits.startIndex)
        }
        return Int(digits)
    }

    // MARK: Marker
    //
    // Records that WE are the ones holding the kernel flag on, so a crash can be
    // cleaned up at next launch without touching a flag the user set themselves.

    private static var markerFile: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        let directory = base.appendingPathComponent("SaBiSysWidget", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory.appendingPathComponent("kernel-sleep-flag")
    }

    private static func markerExists() -> Bool {
        FileManager.default.fileExists(atPath: markerFile.path)
    }

    private static func writeMarker(_ set: Bool) {
        if set {
            try? "1".write(to: markerFile, atomically: true, encoding: .utf8)
        } else {
            try? FileManager.default.removeItem(at: markerFile)
        }
    }

    private static func run(_ path: String, _ arguments: [String]) -> (status: Int32, output: String) {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: path)
        task.arguments = arguments
        let pipe = Pipe()
        task.standardOutput = pipe
        task.standardError = FileHandle.nullDevice
        do { try task.run() } catch { return (-1, "") }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        task.waitUntilExit()
        return (task.terminationStatus, String(data: data, encoding: .utf8) ?? "")
    }
}

// MARK: - Edges

enum ResizeEdge {
    case none, left, right, top, bottom, topLeft, topRight, bottomLeft, bottomRight

    var anchorsRight: Bool { self == .left || self == .topLeft || self == .bottomLeft }
    var anchorsTop: Bool { self == .bottom || self == .bottomLeft || self == .bottomRight }
    var changesWidth: Bool { self != .top && self != .bottom && self != .none }
    var changesHeight: Bool { self != .left && self != .right && self != .none }

    var cursor: NSCursor {
        switch self {
        case .left, .right: return .resizeLeftRight
        case .top, .bottom: return .resizeUpDown
        case .topLeft, .topRight, .bottomLeft, .bottomRight: return .resizeLeftRight
        case .none: return .arrow
        }
    }
}

// MARK: - The widget
//
// This view IS the window's content view: there is no NSVisualEffectView and no
// layer-clipped container. The rounded shape is a drawn path, which is both
// perfectly antialiased and as transparent as we want it to be.

final class WidgetView: NSView {

    private var cpu: Double = 0
    private var memUsed: UInt64 = 0
    private var memTotal: UInt64 = ProcessInfo.processInfo.physicalMemory
    private var history: [Double] = []
    private var processes: [ProcessEntry] = []

    /// Called on a double-click anywhere on the widget.
    var onToggleCollapse: (() -> Void)?
    /// Called once, after an edge-drag resize finishes.
    var onResizeFinished: (() -> Void)?

    var sort: ProcessSort = .cpu {
        didSet { needsDisplay = true }
    }

    var collapsed = false {
        didSet { needsDisplay = true }
    }

    var keepAwake = false {
        didSet { needsDisplay = true }
    }

    /// e.g. "3 idle apps holding 4.1G" — nil hides the line entirely.
    var reclaimSummary: String? {
        didSet { needsDisplay = true }
    }

    var cornerRadius: CGFloat = Config.cornerRadius {
        didSet { needsDisplay = true }
    }

    /// Alpha of the dark scrim drawn behind the content. 0 = fully see-through.
    var scrimAlpha: CGFloat = Config.opacityLevels[Config.defaultOpacityIndex].scrim {
        didSet { needsDisplay = true }
    }

    override var isFlipped: Bool { true }              // draw top-down
    override var isOpaque: Bool { false }
    override var mouseDownCanMoveWindow: Bool { false } // we drag by hand, see mouseDown

    // The app is an accessory and the panel can never become key, so every
    // click arrives as a "first mouse" — accept it or nothing works.
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        needsDisplay = true                            // relayout on live resize
    }

    // MARK: Input
    //
    // Dragging is done by hand rather than with isMovableByWindowBackground or
    // performDrag(with:), because both run a modal AppKit tracking loop that
    // makes the second click of a double-click unreliable — and neither leaves
    // room for edge resizing.

    private var dragGrab: NSPoint?
    private var activeEdge: ResizeEdge = .none
    private var resizeStartFrame: NSRect = .zero
    private var resizeStartMouse: NSPoint = .zero

    private func edge(at point: NSPoint) -> ResizeEdge {
        let margin = Config.resizeMargin
        let nearLeft = point.x <= margin
        let nearRight = point.x >= bounds.width - margin
        // Flipped view: small y is the visual top.
        let nearTop = !collapsed && point.y <= margin
        let nearBottom = !collapsed && point.y >= bounds.height - margin

        switch (nearTop, nearBottom, nearLeft, nearRight) {
        case (true, _, true, _):  return .topLeft
        case (true, _, _, true):  return .topRight
        case (_, true, true, _):  return .bottomLeft
        case (_, true, _, true):  return .bottomRight
        case (true, _, _, _):     return .top
        case (_, true, _, _):     return .bottom
        case (_, _, true, _):     return .left
        case (_, _, _, true):     return .right
        default:                  return .none
        }
    }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)

        if event.modifierFlags.contains(.control) {     // ctrl-click = context menu
            reset()
            super.mouseDown(with: event)
            return
        }

        let hit = edge(at: point)
        if hit != .none, event.clickCount < 2, let window = window {
            activeEdge = hit
            resizeStartFrame = window.frame
            resizeStartMouse = NSEvent.mouseLocation
            return
        }

        if event.clickCount >= 2 {
            reset()
            onToggleCollapse?()
            return
        }

        dragGrab = event.locationInWindow              // where inside the panel we grabbed
    }

    override func mouseDragged(with event: NSEvent) {
        guard let window = window else { return }

        if activeEdge != .none {
            resize(window: window)
            return
        }

        guard let grab = dragGrab else { return }
        let mouse = NSEvent.mouseLocation              // screen coordinates
        window.setFrameOrigin(NSPoint(x: mouse.x - grab.x, y: mouse.y - grab.y))
    }

    override func mouseUp(with event: NSEvent) {
        let wasResizing = activeEdge != .none
        reset()
        if wasResizing { onResizeFinished?() }
    }

    private func reset() {
        dragGrab = nil
        activeEdge = .none
    }

    private func resize(window: NSWindow) {
        let mouse = NSEvent.mouseLocation
        let dx = mouse.x - resizeStartMouse.x
        let dy = mouse.y - resizeStartMouse.y
        let start = resizeStartFrame

        var width = start.width
        var height = start.height

        if activeEdge.changesWidth {
            width = activeEdge.anchorsRight ? start.width - dx : start.width + dx
        }
        if activeEdge.changesHeight && !collapsed {
            height = activeEdge.anchorsTop ? start.height - dy : start.height + dy
        }

        width = min(max(width, Config.minSize.width), Config.maxSize.width)
        height = collapsed
            ? start.height
            : min(max(height, Config.minSize.height), Config.maxSize.height)

        // Growing upward past the visible area would tuck the header under the
        // menu bar, which sits at a higher window level than we do.
        if !activeEdge.anchorsTop, let visible = (window.screen ?? NSScreen.main)?.visibleFrame {
            height = max(Config.minSize.height, min(height, visible.maxY - start.minY))
        }

        let x = activeEdge.anchorsRight ? start.maxX - width : start.minX
        let y = activeEdge.anchorsTop ? start.maxY - height : start.minY
        window.setFrame(NSRect(x: x, y: y, width: width, height: height), display: true)
    }

    // MARK: Cursor
    //
    // The app is an accessory and never becomes active, so AppKit won't deliver
    // mouseMoved: — a global monitor is the only way to get resize cursors. It
    // only ever touches the cursor while the pointer is over our own edges.

    private var cursorMonitor: Any?
    private var cursorOwned = false

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard window != nil, cursorMonitor == nil else { return }
        cursorMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.mouseMoved]) { [weak self] _ in
            self?.updateCursorFromPointer()
        }
    }

    deinit {
        if let monitor = cursorMonitor { NSEvent.removeMonitor(monitor) }
    }

    private func updateCursorFromPointer() {
        guard activeEdge == .none else { return }       // mid-resize: leave the cursor alone
        guard let window = window else { return }
        let inWindow = window.convertPoint(fromScreen: NSEvent.mouseLocation)
        let point = convert(inWindow, from: nil)

        if bounds.contains(point) {
            let hit = edge(at: point)
            if hit != .none {
                hit.cursor.set()
                cursorOwned = true
                return
            }
        }
        if cursorOwned {                               // only reset a cursor we set
            NSCursor.arrow.set()
            cursorOwned = false
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        let existing = trackingAreas
        for area in existing { removeTrackingArea(area) }
        addTrackingArea(NSTrackingArea(rect: .zero,
                                       options: [.mouseMoved, .mouseEnteredAndExited,
                                                 .activeAlways, .inVisibleRect],
                                       owner: self,
                                       userInfo: nil))
    }

    override func mouseMoved(with event: NSEvent) {
        updateCursorFromPointer()
    }

    override func mouseExited(with event: NSEvent) {
        guard cursorOwned else { return }
        NSCursor.arrow.set()
        cursorOwned = false
    }

    // MARK: Data in

    func apply(_ sample: StatsSample) {
        cpu = sample.cpu
        memUsed = sample.memUsed
        memTotal = max(sample.memTotal, 1)
        history.append(sample.cpu)
        if history.count > Config.historyLength {
            history.removeFirst(history.count - Config.historyLength)
        }
        needsDisplay = true
    }

    func apply(processes entries: [ProcessEntry]) {
        processes = entries
        needsDisplay = true
    }

    // MARK: Layout

    private struct Layout {
        let pad: CGFloat = 16
        let rowHeight: CGFloat = 19
        var sparklineHeight: CGFloat = 28
        var dividerY: CGFloat = 0
        var listHeaderY: CGFloat = 0
        var firstRowY: CGFloat = 0
        var rowCount: Int = 0
        var reclaimY: CGFloat = 0        // 0 = no reclaim line

        let headerY: CGFloat = 12
        let cpuLabelY: CGFloat = 32
        let cpuValueY: CGFloat = 27
        let cpuBarY: CGFloat = 54
        let ramLabelY: CGFloat = 73
        let ramValueY: CGFloat = 68
        let ramBarY: CGFloat = 95
        let detailY: CGFloat = 107
        let sparklineY: CGFloat = 128
    }

    private func layout(for size: NSSize, reclaim: Bool) -> Layout {
        var layout = Layout()
        // Extra height goes mostly to the process list, a little to the graph.
        let extra = max(0, size.height - Config.size.height)
        layout.sparklineHeight = 28 + min(extra * 0.30, 70)
        layout.dividerY = layout.sparklineY + layout.sparklineHeight + 11
        layout.listHeaderY = layout.dividerY + 9
        layout.firstRowY = layout.listHeaderY + 20

        var available = size.height - layout.firstRowY - 12
        if reclaim { available -= layout.rowHeight }      // give the notice a row
        layout.rowCount = max(0, Int((available / layout.rowHeight).rounded(.down)))

        if reclaim {
            layout.reclaimY = layout.firstRowY + CGFloat(layout.rowCount) * layout.rowHeight + 3
        }
        return layout
    }

    // MARK: Drawing

    override func draw(_ dirtyRect: NSRect) {
        drawBackground()
        if collapsed {
            drawCollapsed()
        } else {
            drawExpanded()
        }
    }

    /// The whole panel: a rounded scrim plus a hairline, both drawn as paths so
    /// the corners are properly antialiased rather than layer-clipped.
    private func drawBackground() {
        guard bounds.width > 2, bounds.height > 2 else { return }

        if scrimAlpha > 0 {
            Theme.scrim.withAlphaComponent(scrimAlpha).setFill()
            NSBezierPath(roundedRect: bounds, xRadius: cornerRadius, yRadius: cornerRadius).fill()
        }

        // A white hairline vanishes on a light desktop and a black one on a dark
        // desktop, so draw both: dark outside, light just inside.
        let outer = bounds.insetBy(dx: 0.5, dy: 0.5)
        let outerPath = NSBezierPath(roundedRect: outer,
                                     xRadius: max(0, cornerRadius - 0.5),
                                     yRadius: max(0, cornerRadius - 0.5))
        outerPath.lineWidth = 1
        Theme.borderUnder.setStroke()
        outerPath.stroke()

        let inner = bounds.insetBy(dx: 1.5, dy: 1.5)
        let innerPath = NSBezierPath(roundedRect: inner,
                                     xRadius: max(0, cornerRadius - 1.5),
                                     yRadius: max(0, cornerRadius - 1.5))
        innerPath.lineWidth = 1
        Theme.border.setStroke()
        innerPath.stroke()
    }

    private func drawCollapsed() {
        let memFraction = Double(memUsed) / Double(memTotal)
        drawCompactStat("CPU", value: percentString(cpu), fraction: cpu, x: 15)
        drawCompactStat("RAM", value: percentString(memFraction), fraction: memFraction, x: 101)
        if keepAwake {
            drawAwakeBadge(x: bounds.width - 46, centerY: bounds.height / 2, withLabel: false)
        }
    }

    /// Amber dot (plus "AWAKE" when there's room) shown while sleep is blocked.
    private func drawAwakeBadge(x: CGFloat, centerY: CGFloat, withLabel: Bool) {
        let color = NSColor(srgbRed: 1.0, green: 0.78, blue: 0.26, alpha: 1)
        color.setFill()
        NSBezierPath(ovalIn: NSRect(x: x, y: centerY - 3, width: 6, height: 6)).fill()

        guard withLabel else { return }
        NSAttributedString(string: "AWAKE", attributes: [
            .font: NSFont.systemFont(ofSize: 9, weight: .bold),
            .foregroundColor: color,
            .shadow: Theme.halo,
            .kern: 0.8
        ]).draw(at: NSPoint(x: x + 10, y: centerY - 6))
    }

    private func drawCompactStat(_ label: String, value: String, fraction: Double, x: CGFloat) {
        // draw(at:) rather than draw(in:) so the halo isn't clipped by a tight rect.
        NSAttributedString(string: label, attributes: [
            .font: NSFont.systemFont(ofSize: 10, weight: .semibold),
            .foregroundColor: Theme.text(0.78),
            .shadow: Theme.halo,
            .kern: 0.6
        ]).draw(at: NSPoint(x: x, y: 13))

        NSAttributedString(string: value, attributes: [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .semibold),
            .foregroundColor: Theme.level(fraction),
            .shadow: Theme.halo
        ]).draw(at: NSPoint(x: x + 31, y: 10))
    }

    private func drawExpanded() {
        let layout = self.layout(for: bounds.size, reclaim: reclaimSummary != nil)
        let pad = layout.pad
        let contentWidth = bounds.width - pad * 2
        let memFraction = Double(memUsed) / Double(memTotal)

        drawLabel("SYSTEM", size: 10, weight: .semibold,
                  color: Theme.text(0.78), x: pad, y: layout.headerY, tracking: 1.4)
        if keepAwake {
            drawAwakeBadge(x: pad + 62, centerY: layout.headerY + 7, withLabel: true)
        }

        drawLabel("CPU", size: 12, weight: .medium,
                  color: Theme.text(0.88), x: pad, y: layout.cpuLabelY)
        drawValue(percentString(cpu), y: layout.cpuValueY, pad: pad)
        drawBar(fraction: cpu, x: pad, y: layout.cpuBarY, width: contentWidth)

        drawLabel("RAM", size: 12, weight: .medium,
                  color: Theme.text(0.88), x: pad, y: layout.ramLabelY)
        drawValue(percentString(memFraction), y: layout.ramValueY, pad: pad)
        drawBar(fraction: memFraction, x: pad, y: layout.ramBarY, width: contentWidth)

        drawLabel(memoryDetail(), size: 11, weight: .regular,
                  color: Theme.text(0.76), x: pad, y: layout.detailY)

        drawSparkline(in: NSRect(x: pad, y: layout.sparklineY,
                                 width: contentWidth, height: layout.sparklineHeight))

        let dividerRect = NSRect(x: pad, y: layout.dividerY, width: contentWidth, height: 1)
        Theme.dividerUnder.setFill()
        NSBezierPath(rect: dividerRect).fill()
        Theme.divider.setFill()
        NSBezierPath(rect: dividerRect).fill()

        drawLabel("TOP PROCESSES", size: 10, weight: .semibold,
                  color: Theme.text(0.78), x: pad, y: layout.listHeaderY, tracking: 1.1)
        drawColumnHeader(sort == .memory ? "MEM" : "CPU", y: layout.listHeaderY, pad: pad)

        if let summary = reclaimSummary, layout.reclaimY > 0 {
            drawReclaimNotice(summary, y: layout.reclaimY, pad: pad)
        }

        guard layout.rowCount > 0 else { return }

        if processes.isEmpty {
            drawLabel("sampling…", size: 12, weight: .regular,
                      color: Theme.text(0.72), x: pad, y: layout.firstRowY)
            return
        }

        var rowY = layout.firstRowY
        for entry in processes.prefix(layout.rowCount) {
            drawProcessRow(entry, y: rowY, pad: pad, width: contentWidth)
            rowY += layout.rowHeight
        }
    }

    private func drawReclaimNotice(_ text: String, y: CGFloat, pad: CGFloat) {
        let amber = NSColor(srgbRed: 1.0, green: 0.80, blue: 0.32, alpha: 1)
        amber.setFill()
        NSBezierPath(ovalIn: NSRect(x: pad, y: y + 5, width: 5, height: 5)).fill()

        NSAttributedString(string: text, attributes: [
            .font: NSFont.systemFont(ofSize: 11, weight: .medium),
            .foregroundColor: amber,
            .shadow: Theme.halo
        ]).draw(at: NSPoint(x: pad + 10, y: y))
    }

    private func drawLabel(_ text: String, size: CGFloat, weight: NSFont.Weight,
                           color: NSColor, x: CGFloat, y: CGFloat, tracking: CGFloat = 0) {
        var attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: size, weight: weight),
            .foregroundColor: color,
            .shadow: Theme.halo
        ]
        if tracking != 0 { attributes[.kern] = tracking }
        NSAttributedString(string: text, attributes: attributes).draw(at: NSPoint(x: x, y: y))
    }

    /// Right-aligned by measuring rather than by paragraph style, so the halo
    /// isn't sliced off at the edge of a bounding rect.
    private func drawRightAligned(_ string: NSAttributedString, rightEdge: CGFloat, y: CGFloat) {
        let width = string.size().width
        string.draw(at: NSPoint(x: max(0, rightEdge - width), y: y))
    }

    private func drawValue(_ text: String, y: CGFloat, pad: CGFloat) {
        let string = NSAttributedString(string: text, attributes: [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 16, weight: .semibold),
            .foregroundColor: Theme.text(1.0),
            .shadow: Theme.halo
        ])
        // Leave room on the right for the chevron button.
        drawRightAligned(string, rightEdge: bounds.width - pad - 26, y: y)
    }

    private func drawColumnHeader(_ text: String, y: CGFloat, pad: CGFloat) {
        let string = NSAttributedString(string: text, attributes: [
            .font: NSFont.systemFont(ofSize: 10, weight: .semibold),
            .foregroundColor: Theme.text(0.72),
            .shadow: Theme.halo
        ])
        drawRightAligned(string, rightEdge: bounds.width - pad, y: y)
    }

    private func drawProcessRow(_ entry: ProcessEntry, y: CGFloat, pad: CGFloat, width: CGFloat) {
        let valueWidth: CGFloat = 56

        let nameStyle = NSMutableParagraphStyle()
        nameStyle.lineBreakMode = .byTruncatingTail
        NSAttributedString(string: entry.name, attributes: [
            .font: NSFont.systemFont(ofSize: 12, weight: .regular),
            .foregroundColor: Theme.text(0.88),
            .shadow: Theme.halo,
            .paragraphStyle: nameStyle
        ]).draw(in: NSRect(x: pad, y: y, width: max(1, width - valueWidth - 8), height: 18))

        let text: String
        if sort == .memory {
            text = formatBytes(entry.memory)
        } else {
            let percent = entry.cpu.isFinite ? Int(max(0, min(99_999, entry.cpu)).rounded()) : 0
            text = "\(percent)%"
        }
        let value = NSAttributedString(string: text, attributes: [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium),
            .foregroundColor: Theme.text(0.96),
            .shadow: Theme.halo
        ])
        drawRightAligned(value, rightEdge: pad + width, y: y)
    }

    private func drawBar(fraction: Double, x: CGFloat, y: CGFloat, width: CGFloat) {
        let height: CGFloat = 6
        let radius = height / 2
        let track = NSBezierPath(roundedRect: NSRect(x: x, y: y, width: width, height: height),
                                 xRadius: radius, yRadius: radius)
        Theme.barTrackUnder.setFill()
        track.fill()
        Theme.barTrack.setFill()
        track.fill()

        let clamped = max(0, min(1, fraction))
        guard clamped > 0 else { return }
        let filledWidth = max(height, width * CGFloat(clamped))
        Theme.level(clamped).setFill()
        NSBezierPath(roundedRect: NSRect(x: x, y: y, width: filledWidth, height: height),
                     xRadius: radius, yRadius: radius).fill()
    }

    private func drawSparkline(in rect: NSRect) {
        let base = NSBezierPath(roundedRect: rect, xRadius: 6, yRadius: 6)
        Theme.sparklineBaseUnder.setFill()
        base.fill()
        Theme.sparklineBase.setFill()
        base.fill()

        guard history.count > 1 else { return }
        let plot = rect.insetBy(dx: 5, dy: 5)
        guard plot.width > 0, plot.height > 0 else { return }
        let step = plot.width / CGFloat(max(Config.historyLength - 1, 1))
        let offset = CGFloat(Config.historyLength - history.count)

        let line = NSBezierPath()
        var firstX: CGFloat = plot.minX
        var lastX: CGFloat = plot.minX

        for (index, value) in history.enumerated() {
            let x = plot.minX + (offset + CGFloat(index)) * step
            let y = plot.maxY - plot.height * CGFloat(max(0, min(1, value)))
            let point = NSPoint(x: x, y: y)
            if index == 0 {
                line.move(to: point)
                firstX = x
            } else {
                line.line(to: point)
            }
            lastX = x
        }

        if let area = line.copy() as? NSBezierPath {
            area.line(to: NSPoint(x: lastX, y: plot.maxY))
            area.line(to: NSPoint(x: firstX, y: plot.maxY))
            area.close()
            Theme.level(cpu).withAlphaComponent(0.20).setFill()
            area.fill()
        }

        Theme.level(cpu).withAlphaComponent(0.95).setStroke()
        line.lineWidth = 1.4
        line.lineJoinStyle = .round
        line.stroke()
    }

    // MARK: Formatting helpers

    private func percentString(_ value: Double) -> String {
        "\(Int((max(0, min(1, value)) * 100).rounded()))%"
    }

    private func memoryDetail() -> String {
        let gb = 1024.0 * 1024.0 * 1024.0
        let used = Double(memUsed) / gb
        let total = Double(memTotal) / gb
        return String(format: "%.1f GB of %.0f GB used", used, total)
    }

    private func formatBytes(_ bytes: UInt64) -> String {
        let megabytes = Double(bytes) / (1024.0 * 1024.0)
        if megabytes >= 1023.5 { return String(format: "%.1fG", megabytes / 1024.0) }
        return String(format: "%.0fM", megabytes)
    }
}

// MARK: - Chevron

/// Same first-mouse problem as the widget view: the panel is never key, so the
/// button has to opt in to receiving that first click.
final class ChevronButton: NSButton {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

// MARK: - App

final class AppDelegate: NSObject, NSApplicationDelegate {

    private let reader = StatsReader()
    private let sampler = ProcessSampler()
    private let keepAwake = KeepAwake()
    private let idleWatcher = IdleWatcher()
    private let toast = Toast()
    private let logger = MemoryLogger()
    private var panel: NSPanel?
    private var widget: WidgetView?
    private var chevron: ChevronButton?
    private var timer: Timer?
    private var saveTimer: Timer?
    private var alwaysOnTop = true
    private var collapsed = false
    private var isAnimating = false
    private var userSize = Config.size          // the size the user dragged to
    private var opacityIndex = Config.defaultOpacityIndex
    private var tickCount = 0
    private var lastEntries: [ProcessEntry] = []
    private var sort: ProcessSort = .cpu
    private var sortByCPUItem: NSMenuItem?
    private var sortByMemoryItem: NSMenuItem?
    private var collapseItem: NSMenuItem?
    private var opacityItems: [NSMenuItem] = []
    private var keepAwakeItem: NSMenuItem?
    private var keepAwakeStatusItem: NSMenuItem?
    private var keepAwakeSetupItem: NSMenuItem?
    private var loggingItem: NSMenuItem?
    private var signalSources: [DispatchSourceSignal] = []
    private var reclaimItem: NSMenuItem?
    private var reclaimCandidates: [ReclaimCandidate] = []
    private var notifiedAt: [String: TimeInterval] = [:]
    private var reclaimTimer: Timer?
    private var watchingSince = ProcessInfo.processInfo.systemUptime
    private var lastStrays: [StrayBrowser] = []
    private var strayItem: NSMenuItem?
    private var highMemorySamples = 0
    private var lastWatchdogFire: TimeInterval = -.infinity
    private var runawayWarnedAt: [String: TimeInterval] = [:]
    private var recentlyKilled: Set<Int32> = []
    private var strayFirstSeen: [Int32: TimeInterval] = [:]

    func applicationDidFinishLaunching(_ notification: Notification) {
        keepAwake.onChange = { [weak self] in self?.keepAwakeChanged() }
        keepAwake.onAutoOff = { [weak self] reason in self?.keepAwakeAutoOff(reason) }
        keepAwake.reconcileAtLaunch()
        installSignalHandlers()

        // Belt and braces on top of the uptime clock: restart the idle timers
        // when the machine wakes, so nothing looks idle just because it slept.
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            self?.idleWatcher.resetBaseline()
            self?.watchingSince = ProcessInfo.processInfo.systemUptime
            self?.highMemorySamples = 0          // pre-sleep samples aren't "sustained"
            self?.strayFirstSeen = [:]
        }

        buildPanel()

        _ = reader.read()                              // prime the CPU tick delta
        let timer = Timer(timeInterval: Config.refreshInterval, repeats: true) { [weak self] _ in
            self?.tick()
        }
        RunLoop.main.add(timer, forMode: .common)      // keeps updating while dragging
        self.timer = timer
        tick()

        let scan = Timer(timeInterval: Config.reclaimScanInterval, repeats: true) { [weak self] _ in
            self?.scanForIdleApps()
        }
        RunLoop.main.add(scan, forMode: .common)
        reclaimTimer = scan
    }

    func applicationWillTerminate(_ notification: Notification) {
        keepAwake.setOn(false)                         // never leave the Mac unable to sleep
        logger.event("widget quit")
        saveState()
    }

    /// launchctl bootout, logout and `kill` all send SIGTERM, which AppKit does
    /// not turn into applicationWillTerminate — so undo the kernel flag here too.
    private func installSignalHandlers() {
        for number in [SIGTERM, SIGINT, SIGHUP] {
            signal(number, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: number, queue: .main)
            source.setEventHandler { [weak self] in
                self?.keepAwake.setOn(false)
                self?.logger.event("widget quit (signal)")
                self?.saveState()
                exit(0)
            }
            source.resume()
            signalSources.append(source)
        }
    }

    private func tick() {
        let sample = reader.read()
        widget?.apply(sample)
        refreshKeepAwakeMenu()
        checkMemoryHighWater(sample)

        if tickCount % Config.logEveryTicks == 0, !lastEntries.isEmpty, logger.isEnabled {
            logger.record(sample: sample, swap: reader.swapUsed(),
                          entries: lastEntries, strays: lastStrays.count)
        }

        // Keep sampling while minimised, just far less often — the list isn't
        // drawn, but the idle watcher needs a continuous picture.
        let every = collapsed ? Config.collapsedRefreshEvery : Config.processRefreshEvery
        if tickCount % every == 0 {
            refreshProcesses()
        }
        tickCount += 1
    }

    /// Fold a fresh sample into the watcher, the cache and the view.
    private func ingest(_ snapshot: ProcessSnapshot) {
        lastEntries = snapshot.entries

        // A browser is only "stray" once we've seen it orphaned in two separate
        // samples — that rules out the instant between a parent exiting and its
        // child tearing itself down. Killed pids are filtered out because the
        // snapshot may predate the kill.
        let now = ProcessInfo.processInfo.systemUptime
        var seen: [Int32: TimeInterval] = [:]
        var confirmed: [StrayBrowser] = []
        for stray in snapshot.strayBrowsers where !recentlyKilled.contains(stray.pid) {
            let first = strayFirstSeen[stray.pid] ?? now
            seen[stray.pid] = first
            if first < now { confirmed.append(stray) }
        }
        strayFirstSeen = seen
        lastStrays = confirmed

        // The watcher needs the FULL list — an idle app is at 0% CPU and would
        // never survive the ranking below.
        idleWatcher.observe(snapshot.entries)
        widget?.apply(processes: rank(snapshot.entries))
        updateStrayMenu()
    }

    private func refreshProcesses() {
        sampler.refresh { [weak self] snapshot in self?.ingest(snapshot) }
    }

    private func rank(_ entries: [ProcessEntry]) -> [ProcessEntry] {
        let sorted: [ProcessEntry]
        switch sort {
        case .cpu:
            sorted = entries.sorted { $0.cpu > $1.cpu }
        case .memory:
            sorted = entries.sorted { $0.memory > $1.memory }
        }
        return Array(sorted.prefix(Config.maxProcessRows))
    }

    // MARK: Window

    private func buildPanel() {
        let saved = loadState()
        collapsed = saved?.collapsed ?? false
        userSize = clamp(saved?.size ?? Config.size)
        opacityIndex = min(max(saved?.opacity ?? Config.defaultOpacityIndex, 0),
                           Config.opacityLevels.count - 1)
        logger.restore(enabled: saved?.logging ?? true)
        logger.event("widget started")

        let size = NSSize(width: userSize.width,
                          height: collapsed ? Config.collapsedHeight : userSize.height)
        let frame = NSRect(origin: .zero, size: size)
        let radius = collapsed ? Config.collapsedCornerRadius : Config.cornerRadius

        let panel = NSPanel(contentRect: frame,
                            styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered,
                            defer: false)
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = false                        // a shadow would defeat "transparent"
        panel.hidesOnDeactivate = false
        panel.acceptsMouseMovedEvents = true           // needed for resize cursors
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary]

        let widget = WidgetView(frame: frame)
        widget.sort = sort
        widget.collapsed = collapsed
        widget.cornerRadius = radius
        widget.scrimAlpha = Config.opacityLevels[opacityIndex].scrim
        widget.menu = makeMenu()
        widget.onToggleCollapse = { [weak self] in self?.toggleCollapsed(nil) }
        widget.onResizeFinished = { [weak self] in self?.resizeFinished() }

        let chevron = ChevronButton(frame: .zero)
        chevron.isBordered = false
        chevron.title = ""
        chevron.imagePosition = .imageOnly
        chevron.contentTintColor = Theme.text(0.88)
        chevron.shadow = Theme.halo          // the glyph needs the same halo as the text
        chevron.target = self
        chevron.action = #selector(toggleCollapsed(_:))
        chevron.refusesFirstResponder = true
        chevron.toolTip = "Minimise / maximise"
        // The widget view is flipped, so the flexible margin below the button is
        // .maxYMargin — that is what pins it to the visual top.
        chevron.autoresizingMask = [.minXMargin, .maxYMargin]
        chevron.menu = widget.menu
        widget.addSubview(chevron)

        panel.contentView = widget

        self.panel = panel
        self.widget = widget
        self.chevron = chevron

        // We persist the TOP-LEFT corner, so resizing and collapsing pivot
        // around a fixed point instead of drifting.
        let topLeft = validTopLeft(saved?.topLeft) ?? defaultTopLeft()
        panel.setFrame(NSRect(x: topLeft.x, y: topLeft.y - size.height,
                              width: size.width, height: size.height),
                       display: false)

        updateChevron()
        panel.orderFrontRegardless()

        NotificationCenter.default.addObserver(forName: NSWindow.didMoveNotification,
                                              object: panel,
                                              queue: .main) { [weak self] _ in
            self?.scheduleSave()
        }
    }

    private func clamp(_ size: NSSize) -> NSSize {
        NSSize(width: min(max(size.width, Config.minSize.width), Config.maxSize.width),
               height: min(max(size.height, Config.minSize.height), Config.maxSize.height))
    }

    private func defaultTopLeft() -> NSPoint {
        guard let screen = NSScreen.main else { return NSPoint(x: 120, y: 600) }
        let visible = screen.visibleFrame
        return NSPoint(x: visible.maxX - userSize.width - 24, y: visible.maxY - 24)
    }

    /// Only accept a remembered position if it still lands on a connected screen.
    private func validTopLeft(_ point: NSPoint?) -> NSPoint? {
        guard let point = point else { return nil }
        let probeHeight = Config.collapsedHeight
        let probe = NSRect(x: point.x, y: point.y - probeHeight,
                           width: userSize.width, height: probeHeight)
        let onScreen = NSScreen.screens.contains { $0.visibleFrame.intersects(probe) }
        return onScreen ? point : nil
    }

    private func resizeFinished() {
        guard let panel = panel else { return }
        if collapsed {
            userSize.width = panel.frame.width
        } else {
            userSize = panel.frame.size
        }
        updateChevron()
        saveState()
    }

    // MARK: Minimise / maximise

    @objc private func toggleCollapsed(_ sender: Any?) {
        setCollapsed(!collapsed)
    }

    private func setCollapsed(_ value: Bool) {
        // setFrame(animate:) spins the run loop, so a second click mid-animation
        // would re-enter this and fight over the target frame.
        guard let panel = panel, !isAnimating else { return }
        isAnimating = true
        defer { isAnimating = false }

        if value {                                    // collapsing: remember the open height
            userSize.height = panel.frame.height
        }

        collapsed = value
        widget?.collapsed = value
        widget?.cornerRadius = value ? Config.collapsedCornerRadius : Config.cornerRadius

        let size = NSSize(width: userSize.width,
                          height: value ? Config.collapsedHeight : userSize.height)
        let topY = panel.frame.maxY                   // pivot on the top edge
        var target = NSRect(x: panel.frame.minX, y: topY - size.height,
                            width: size.width, height: size.height)

        // Expanding near the bottom of the screen would otherwise grow the panel
        // straight off the display — and then persist that position.
        if let visible = (panel.screen ?? NSScreen.main)?.visibleFrame {
            target.origin.x = min(max(target.minX, visible.minX), visible.maxX - size.width)
            target.origin.y = min(max(target.minY, visible.minY), visible.maxY - size.height)
        }

        panel.setFrame(target, display: true, animate: true)

        updateChevron()
        collapseItem?.title = value ? "Maximise" : "Minimise"
        if !value {
            widget?.apply(processes: [])              // avoid a flash of pre-collapse rows
            refreshProcesses()
            refreshIdleCandidates()                   // don't draw a 10-minute-old summary
        }
        saveState()
    }

    /// Chevron points the way the panel will go: up to collapse, down to expand.
    private func updateChevron() {
        guard let chevron = chevron, let panel = panel else { return }
        let symbol = collapsed ? "chevron.down" : "chevron.up"
        let configuration = NSImage.SymbolConfiguration(pointSize: 10, weight: .semibold)
        if let image = NSImage(systemSymbolName: symbol, accessibilityDescription: "Minimise or maximise") {
            chevron.image = image.withSymbolConfiguration(configuration)
            chevron.imagePosition = .imageOnly
        } else {
            // Fallback if SF Symbols is unavailable. contentTintColor doesn't
            // colour a plain title, so the glyph has to be attributed.
            chevron.image = nil
            chevron.imagePosition = .noImage
            chevron.attributedTitle = NSAttributedString(
                string: collapsed ? "▾" : "▴",
                attributes: [.font: NSFont.systemFont(ofSize: 12, weight: .semibold),
                             .foregroundColor: Theme.text(0.88)])
        }

        // Flipped coordinates: y grows downward from the top edge.
        let side: CGFloat = 22
        let y = collapsed ? (panel.frame.height - side) / 2 : 9
        chevron.frame = NSRect(x: panel.frame.width - side - 10, y: y, width: side, height: side)
    }

    // MARK: Idle apps

    /// Triggered by the 10-minute timer, or by hand from the menu. A manual scan
    /// always reports back — including "nothing idle" — and ignores the
    /// once-every-6-hours announcement cooldown.
    // MARK: Memory watchdog

    private func checkMemoryHighWater(_ sample: StatsSample) {
        checkRunawayApp(sample)

        let fraction = Double(sample.memUsed) / Double(max(sample.memTotal, 1))
        guard fraction >= Config.memoryHighWater else {
            highMemorySamples = 0
            return
        }

        // Sustained, not a spike.
        highMemorySamples += 1
        guard highMemorySamples >= Config.memoryHighSamples else { return }
        highMemorySamples = 0

        // And don't nag: once per rearm window at most.
        let now = ProcessInfo.processInfo.systemUptime
        guard now - lastWatchdogFire >= Config.memoryRearmAfter else { return }
        lastWatchdogFire = now

        let percent = Int((fraction * 100).rounded())
        // Killing only happens when macOS itself says it's strained. 80% "used"
        // on its own is normal and healthy — acting on it would be vandalism.
        let mayAct = sample.pressure.isStrained
        let started = sampler.refresh { [weak self] snapshot in
            guard let self = self else { return }
            self.ingest(snapshot)
            self.actOnHighMemory(sample: sample, percent: percent,
                                 mayAct: mayAct, strays: self.lastStrays)
        }
        if !started {
            actOnHighMemory(sample: sample, percent: percent,
                            mayAct: mayAct, strays: lastStrays)
        }
    }

    /// Takes the tick's own sample rather than re-reading: `cpuUsage()` is a
    /// delta against the previous call, so a second read microseconds later
    /// would log 0% or 100% at random.
    private func actOnHighMemory(sample: StatsSample, percent: Int,
                                 mayAct: Bool, strays: [StrayBrowser]) {
        refreshIdleCandidates()

        var lines: [String]
        switch sample.pressure {
        case .warning, .critical:
            lines = ["RAM at \(percent)% — macOS reports memory pressure"]
        case .normal:
            lines = ["RAM at \(percent)% — pressure still normal"]
        case .unknown:
            lines = ["RAM at \(percent)% — pressure unknown"]
        }

        if strays.isEmpty {
            lines.append("   no orphaned test browsers found")
        } else {
            let freed = strays.reduce(UInt64(0)) { $0 + $1.memory }
            let noun = strays.count == 1 ? "browser" : "browsers"
            if mayAct {
                killStrays(strays)
                lines.append("   killed \(strays.count) orphaned headless \(noun) — up to \(AppDelegate.shortBytes(freed))")
            } else {
                lines.append("   \(strays.count) orphaned headless \(noun) holding up to \(AppDelegate.shortBytes(freed))")
                lines.append("   right-click → Clear Stray Test Browsers")
            }
        }

        if reclaimCandidates.isEmpty {
            lines.append("   nothing idle to reclaim")
        } else {
            for candidate in reclaimCandidates.prefix(3) {
                lines.append("   idle: \(candidate.name) — up to \(AppDelegate.shortBytes(candidate.memory))")
            }
            lines.append("   right-click → Reclaim to quit those")
            // Don't let the 10-minute scan immediately repeat what we just said.
            let now = ProcessInfo.processInfo.systemUptime
            for candidate in reclaimCandidates { notifiedAt[candidate.name] = now }
        }

        let note = lines.joined(separator: " | ")
        logger.record(sample: sample, swap: reader.swapUsed(),
                      entries: lastEntries, strays: strays.count, note: note)
        FileHandle.standardError.write(Data((note + "\n").utf8))
        if !collapsed, let frame = panel?.frame { toast.show(lines, anchoredTo: frame) }
    }

    /// A single app ballooning past the ceiling is the thing that ends in a forced
    /// restart, so say so early and by name — no action, just a loud warning.
    private func checkRunawayApp(_ sample: StatsSample) {
        guard let worst = lastEntries.max(by: { $0.memory < $1.memory }),
              worst.memory >= Config.runawayAppBytes else { return }

        let now = ProcessInfo.processInfo.systemUptime
        guard now - (runawayWarnedAt[worst.name] ?? -.infinity) >= Config.runawayRearmAfter else { return }
        runawayWarnedAt[worst.name] = now

        let lines = ["\(worst.name) is at \(AppDelegate.shortBytes(worst.memory))",
                     "   that's one app — a restart-level spike if it keeps going",
                     "   save your work and consider quitting it"]
        let note = "RUNAWAY: \(worst.name) at \(AppDelegate.shortBytes(worst.memory))"
        logger.record(sample: sample, swap: reader.swapUsed(),
                      entries: lastEntries, strays: lastStrays.count, note: note)
        FileHandle.standardError.write(Data((note + "\n").utf8))
        if let frame = panel?.frame { toast.show(lines, anchoredTo: frame) }
    }

    private func killStrays(_ strays: [StrayBrowser]) {
        let freed = strays.reduce(UInt64(0)) { $0 + $1.memory }
        logger.event("KILLED \(strays.count) stray test browsers, up to \(AppDelegate.shortBytes(freed))")
        StrayCleaner.clear(strays)
        let killed = Set(strays.map { $0.pid })
        recentlyKilled.formUnion(killed)
        // A ps snapshot taken before the kill would otherwise resurrect them.
        DispatchQueue.main.asyncAfter(deadline: .now() + 8) { [weak self] in
            self?.recentlyKilled.subtract(killed)
        }
        lastStrays = lastStrays.filter { !killed.contains($0.pid) }
        updateStrayMenu()
    }

    private func updateStrayMenu() {
        guard let item = strayItem else { return }
        guard !lastStrays.isEmpty else {
            item.isHidden = true
            return
        }
        let total = lastStrays.reduce(UInt64(0)) { $0 + $1.memory }
        let noun = lastStrays.count == 1 ? "Browser" : "Browsers"
        item.title = "Clear \(lastStrays.count) Stray Test \(noun) — up to \(AppDelegate.shortBytes(total))"
        item.isHidden = false
    }

    @objc private func toggleLogging(_ sender: NSMenuItem) {
        logger.isEnabled.toggle()
        sender.state = logger.isEnabled ? .on : .off
        saveState()
    }

    @objc private func revealLog(_ sender: Any?) {
        if FileManager.default.fileExists(atPath: logger.logURL.path) {
            NSWorkspace.shared.activateFileViewerSelecting([logger.logURL])
        } else {
            NSWorkspace.shared.open(logger.logURL.deletingLastPathComponent())
        }
    }

    @objc private func clearStrayBrowsers(_ sender: Any?) {
        let strays = lastStrays
        guard !strays.isEmpty else { return }

        let freed = strays.reduce(UInt64(0)) { $0 + $1.memory }
        let noun = strays.count == 1 ? "browser" : "browsers"

        // These get SIGKILLed if they don't go quietly, so show what they are.
        let confirm = NSAlert()
        confirm.messageText = "Kill \(strays.count) orphaned test \(noun)?"
        confirm.informativeText = strays.map { "• \($0.path)" }.joined(separator: "\n")
            + "\n\nThese are Playwright's own downloaded browsers with no parent"
            + " process left. They hold no documents and nothing is driving them."
        confirm.addButton(withTitle: "Kill")
        confirm.addButton(withTitle: "Cancel")
        NSApp.activate(ignoringOtherApps: true)
        guard confirm.runModal() == .alertFirstButtonReturn else { return }

        killStrays(strays)

        if let frame = panel?.frame {
            toast.show(["Cleared \(strays.count) stray test \(noun)",
                        "   up to \(AppDelegate.shortBytes(freed)) returned"],
                       anchoredTo: frame)
        }
    }

    /// Recompute the candidate list, its menu and the summary line. Never toasts.
    private func refreshIdleCandidates() {
        // Only offer things that are real apps we can ask to quit politely.
        // Helper processes and daemons are reported by name in the totals but
        // never listed, because the only way to stop them is a hard signal.
        let appPIDs = Set(NSWorkspace.shared.runningApplications.map { $0.processIdentifier })
        reclaimCandidates = idleWatcher.candidates().filter { candidate in
            candidate.pids.contains(where: appPIDs.contains)
        }
        rebuildReclaimMenu()
        updateReclaimSummary()
    }

    private func scanForIdleApps(force: Bool = false) {
        refreshIdleCandidates()

        guard !reclaimCandidates.isEmpty else {
            if force, let frame = panel?.frame {
                let floor = AppDelegate.shortBytes(Config.reclaimMemoryFloor)
                let minutes = Int(Config.reclaimIdleAfter / 60)
                let watched = ProcessInfo.processInfo.systemUptime - watchingSince
                toast.show(["Nothing idle right now",
                            watched < Config.reclaimIdleAfter
                                ? "   only watching \(AppDelegate.shortDuration(watched)) so far of the \(minutes) min needed"
                                : "   nothing over \(floor) has been quiet for \(minutes) min"],
                           anchoredTo: frame)
            }
            return
        }

        let total = reclaimCandidates.reduce(UInt64(0)) { $0 + $1.memory }
        let noun = reclaimCandidates.count == 1 ? "app" : "apps"

        // Announce a given app at most once every few hours, so something
        // hovering around the threshold can't toast every ten minutes. A manual
        // scan always reports.
        let now = ProcessInfo.processInfo.systemUptime
        if !force {
            let fresh = reclaimCandidates.filter {
                now - (notifiedAt[$0.name] ?? -.infinity) >= Config.reclaimRenotifyAfter
            }
            guard !fresh.isEmpty else { return }
        }

        var lines = ["\(reclaimCandidates.count) idle \(noun) holding up to \(AppDelegate.shortBytes(total))"]
        for candidate in reclaimCandidates.prefix(4) {
            lines.append("   \(candidate.name) — \(AppDelegate.shortBytes(candidate.memory))"
                         + ", idle \(AppDelegate.shortDuration(candidate.idleFor))")
        }
        if reclaimCandidates.count > 4 {
            lines.append("   and \(reclaimCandidates.count - 4) more")
        }
        lines.append("   right-click the widget → Reclaim")

        // Minimising is you asking for quiet, so the timer never interrupts —
        // a manual check always reports. Stamp the cooldown only when we really
        // announced, or a suppressed toast would mute that app for hours.
        guard force || !collapsed, let frame = panel?.frame else { return }
        for candidate in reclaimCandidates { notifiedAt[candidate.name] = now }

        // A stamp older than the renotify window can't suppress anything, and an
        // app that's gone won't return under the same entry — drop both.
        let live = Set(reclaimCandidates.map { $0.name })
        notifiedAt = notifiedAt.filter {
            live.contains($0.key) || now - $0.value < Config.reclaimRenotifyAfter
        }

        toast.show(lines, anchoredTo: frame)
    }

    @objc private func scanIdleAppsNow(_ sender: Any?) {
        // Take a fresh sample first so the numbers are current, then evaluate.
        // If a sample is already running, evaluate with what we have.
        let started = sampler.refresh { [weak self] snapshot in
            self?.ingest(snapshot)
            self?.scanForIdleApps(force: true)
        }
        if !started { scanForIdleApps(force: true) }
    }

    private func updateReclaimSummary() {
        guard !reclaimCandidates.isEmpty else {
            widget?.reclaimSummary = nil
            return
        }
        let total = reclaimCandidates.reduce(UInt64(0)) { $0 + $1.memory }
        let noun = reclaimCandidates.count == 1 ? "app" : "apps"
        widget?.reclaimSummary =
            "\(reclaimCandidates.count) idle \(noun) · up to \(AppDelegate.shortBytes(total))"
    }

    private func rebuildReclaimMenu() {
        guard let item = reclaimItem else { return }

        if reclaimCandidates.isEmpty {
            item.isHidden = true
            item.submenu = nil
            return
        }

        item.isHidden = false
        let submenu = NSMenu()
        for candidate in reclaimCandidates {
            let title = "\(candidate.name) — \(AppDelegate.shortBytes(candidate.memory))"
                + ", idle \(AppDelegate.shortDuration(candidate.idleFor))"
            let entry = NSMenuItem(title: title, action: #selector(reclaimOne(_:)), keyEquivalent: "")
            entry.target = self
            // Keyed by name, not index: the scan timer runs in .common mode and
            // could renumber the list while this submenu is open.
            entry.representedObject = candidate.name
            submenu.addItem(entry)
        }
        submenu.addItem(.separator())
        let all = NSMenuItem(title: "Quit All Listed", action: #selector(reclaimAll(_:)), keyEquivalent: "")
        all.target = self
        submenu.addItem(all)
        item.submenu = submenu
    }

    @objc private func reclaimOne(_ sender: NSMenuItem) {
        guard let name = sender.representedObject as? String,
              let index = reclaimCandidates.firstIndex(where: { $0.name == name }) else { return }
        let candidate = reclaimCandidates.remove(at: index)
        Reclaimer.quit(candidate)
        updateReclaimSummary()
        rebuildReclaimMenu()
    }

    @objc private func reclaimAll(_ sender: Any?) {
        guard !reclaimCandidates.isEmpty else { return }

        // One stray click shouldn't close five apps.
        let confirm = NSAlert()
        confirm.messageText = "Quit \(reclaimCandidates.count) idle apps?"
        confirm.informativeText = reclaimCandidates.map { $0.name }.joined(separator: ", ")
            + "\n\nEach is asked to quit normally, so anything with unsaved work will prompt you."
        confirm.addButton(withTitle: "Quit")
        confirm.addButton(withTitle: "Cancel")
        NSApp.activate(ignoringOtherApps: true)
        guard confirm.runModal() == .alertFirstButtonReturn else { return }

        for candidate in reclaimCandidates { Reclaimer.quit(candidate) }
        reclaimCandidates = []
        updateReclaimSummary()
        rebuildReclaimMenu()
    }

    private static func shortBytes(_ bytes: UInt64) -> String {
        let gigabytes = Double(bytes) / (1024 * 1024 * 1024)
        if gigabytes >= 1 { return String(format: "%.1fG", gigabytes) }
        return String(format: "%.0fM", Double(bytes) / (1024 * 1024))
    }

    private static func shortDuration(_ seconds: TimeInterval) -> String {
        let minutes = Int(seconds / 60)
        if minutes < 60 { return "\(minutes)m" }
        let hours = minutes / 60
        let rest = minutes % 60
        return rest == 0 ? "\(hours)h" : "\(hours)h \(rest)m"
    }

    // MARK: Keep awake

    @objc private func toggleKeepAwake(_ sender: Any?) {
        keepAwake.toggle()
    }

    private func keepAwakeChanged() {
        widget?.keepAwake = keepAwake.isOn
        refreshKeepAwakeMenu()
    }

    private func refreshKeepAwakeMenu() {
        keepAwakeItem?.state = keepAwake.isOn ? .on : .off

        guard let status = keepAwakeStatusItem else { return }
        if keepAwake.isOn {
            let reach = keepAwake.lidClosedActive ? "lid closed OK" : "lid open only"
            let left = keepAwake.remainingText().map { " · off in \($0)" } ?? ""
            status.title = "    \(reach)\(left)"
        } else {
            status.title = "    sleeps normally"
        }
        keepAwakeSetupItem?.isHidden = KeepAwake.closedLidAvailable()
    }

    private func keepAwakeAutoOff(_ reason: String) {
        let notice = NSAlert()
        notice.messageText = "Keep Awake turned off"
        notice.informativeText = "Your Mac can sleep again — \(reason)."
        notice.alertStyle = .informational
        notice.addButton(withTitle: "OK")
        NSApp.activate(ignoringOtherApps: true)
        notice.runModal()
    }

    @objc private func showKeepAwakeSetup(_ sender: Any?) {
        let command = KeepAwake.setupCommand
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(command, forType: .string)

        let alert = NSAlert()
        alert.messageText = "Set up closed-lid keep-awake"
        alert.informativeText = """
        Keeping the Mac awake with the lid shut needs one privileged setting \
        (the kernel's SleepDisabled flag), so it takes a one-time grant.

        The command below has been copied to your clipboard — paste it into \
        Terminal and enter your password. It allows exactly two commands to run \
        without a password and nothing else:

        \(command)

        Then toggle Keep Awake again. Undo it any time with:
        sudo rm \(Config.sudoersPath)
        """
        alert.alertStyle = .informational
        alert.addButton(withTitle: "OK")
        NSApp.activate(ignoringOtherApps: true)
        alert.runModal()
    }

    // MARK: Transparency

    @objc private func setOpacity(_ sender: NSMenuItem) {
        let index = min(max(sender.tag, 0), Config.opacityLevels.count - 1)
        opacityIndex = index
        widget?.scrimAlpha = Config.opacityLevels[index].scrim
        for item in opacityItems {
            item.state = item.tag == index ? .on : .off
        }
        saveState()
    }

    // MARK: Remembering position, size and state

    private lazy var stateFile: URL = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        let directory = base.appendingPathComponent("SaBiSysWidget", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory.appendingPathComponent("state3")
    }()

    /// Dragging fires didMove dozens of times a second — coalesce into one write.
    private func scheduleSave() {
        saveTimer?.invalidate()
        let timer = Timer(timeInterval: 0.4, repeats: false) { [weak self] _ in
            self?.saveState()
        }
        RunLoop.main.add(timer, forMode: .common)
        saveTimer = timer
    }

    private func saveState() {
        guard let panel = panel else { return }
        let height = collapsed ? userSize.height : panel.frame.height
        let text = [
            "\(panel.frame.minX)",
            "\(panel.frame.maxY)",
            collapsed ? "1" : "0",
            "\(panel.frame.width)",
            "\(height)",
            "\(opacityIndex)",
            logger.isEnabled ? "1" : "0"
        ].joined(separator: ",")
        try? text.write(to: stateFile, atomically: true, encoding: .utf8)
    }

    private func loadState() -> (topLeft: NSPoint, collapsed: Bool, size: NSSize,
                                 opacity: Int, logging: Bool)? {
        guard let raw = try? String(contentsOf: stateFile, encoding: .utf8) else { return nil }
        let parts = raw.split(separator: ",").map {
            $0.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard parts.count >= 5,
              let x = Double(parts[0]), let y = Double(parts[1]),
              let width = Double(parts[3]), let height = Double(parts[4]) else { return nil }
        let opacity = parts.count >= 6 ? (Int(parts[5]) ?? Config.defaultOpacityIndex)
                                       : Config.defaultOpacityIndex
        let logging = parts.count >= 7 ? parts[6] != "0" : true
        return (NSPoint(x: x, y: y), parts[2] == "1",
                NSSize(width: width, height: height), opacity, logging)
    }

    // MARK: Right-click menu

    private func makeMenu() -> NSMenu {
        let menu = NSMenu()

        let awake = NSMenuItem(title: "Keep Awake",
                               action: #selector(toggleKeepAwake(_:)), keyEquivalent: "")
        awake.target = self
        awake.state = keepAwake.isOn ? .on : .off
        menu.addItem(awake)
        keepAwakeItem = awake

        let awakeStatus = NSMenuItem(title: "    sleeps normally", action: nil, keyEquivalent: "")
        awakeStatus.isEnabled = false
        menu.addItem(awakeStatus)
        keepAwakeStatusItem = awakeStatus

        let setup = NSMenuItem(title: "    Set Up Closed-Lid Mode…",
                               action: #selector(showKeepAwakeSetup(_:)), keyEquivalent: "")
        setup.target = self
        setup.isHidden = KeepAwake.closedLidAvailable()
        menu.addItem(setup)
        keepAwakeSetupItem = setup

        menu.addItem(.separator())

        // Always visible, so the separators either side are never adjacent
        // (NSMenu doesn't collapse consecutive separators).
        let scanNow = NSMenuItem(title: "Check Idle Apps Now",
                                 action: #selector(scanIdleAppsNow(_:)), keyEquivalent: "")
        scanNow.target = self
        menu.addItem(scanNow)

        let strays = NSMenuItem(title: "Clear Stray Test Browsers",
                                action: #selector(clearStrayBrowsers(_:)), keyEquivalent: "")
        strays.target = self
        strays.isHidden = true          // only when leaked browsers are found
        menu.addItem(strays)
        strayItem = strays

        let logging = NSMenuItem(title: "Memory Log", action: nil, keyEquivalent: "")
        let logMenu = NSMenu()

        let toggle = NSMenuItem(title: "Recording", action: #selector(toggleLogging(_:)), keyEquivalent: "")
        toggle.target = self
        toggle.state = logger.isEnabled ? .on : .off
        logMenu.addItem(toggle)
        loggingItem = toggle

        let reveal = NSMenuItem(title: "Show in Finder", action: #selector(revealLog(_:)), keyEquivalent: "")
        reveal.target = self
        logMenu.addItem(reveal)

        logging.submenu = logMenu
        menu.addItem(logging)

        let reclaim = NSMenuItem(title: "Reclaim", action: nil, keyEquivalent: "")
        reclaim.isHidden = true          // only appears once something is idle
        menu.addItem(reclaim)
        reclaimItem = reclaim

        menu.addItem(.separator())

        let collapse = NSMenuItem(title: collapsed ? "Maximise" : "Minimise",
                                  action: #selector(toggleCollapsed(_:)), keyEquivalent: "")
        collapse.target = self
        menu.addItem(collapse)
        collapseItem = collapse

        menu.addItem(.separator())

        let transparency = NSMenuItem(title: "Transparency", action: nil, keyEquivalent: "")
        let submenu = NSMenu()
        opacityItems = []
        for (index, level) in Config.opacityLevels.enumerated() {
            let item = NSMenuItem(title: level.name,
                                  action: #selector(setOpacity(_:)), keyEquivalent: "")
            item.target = self
            item.tag = index
            item.state = index == opacityIndex ? .on : .off
            submenu.addItem(item)
            opacityItems.append(item)
        }
        transparency.submenu = submenu
        menu.addItem(transparency)

        menu.addItem(.separator())

        let byCPU = NSMenuItem(title: "Sort by CPU",
                               action: #selector(sortByCPU(_:)), keyEquivalent: "")
        byCPU.target = self
        byCPU.state = sort == .cpu ? .on : .off
        menu.addItem(byCPU)
        sortByCPUItem = byCPU

        let byMemory = NSMenuItem(title: "Sort by Memory",
                                  action: #selector(sortByMemory(_:)), keyEquivalent: "")
        byMemory.target = self
        byMemory.state = sort == .memory ? .on : .off
        menu.addItem(byMemory)
        sortByMemoryItem = byMemory

        menu.addItem(.separator())

        let onTop = NSMenuItem(title: "Always on Top",
                               action: #selector(toggleAlwaysOnTop(_:)), keyEquivalent: "")
        onTop.target = self
        onTop.state = alwaysOnTop ? .on : .off
        menu.addItem(onTop)

        let reset = NSMenuItem(title: "Reset Size & Position",
                               action: #selector(resetFrame(_:)), keyEquivalent: "")
        reset.target = self
        menu.addItem(reset)

        menu.addItem(.separator())

        let quit = NSMenuItem(title: "Quit", action: #selector(quitApp(_:)), keyEquivalent: "")
        quit.target = self
        menu.addItem(quit)

        return menu
    }

    private func applySort(_ newSort: ProcessSort) {
        sort = newSort
        widget?.sort = newSort
        sortByCPUItem?.state = newSort == .cpu ? .on : .off
        sortByMemoryItem?.state = newSort == .memory ? .on : .off
        // Re-rank the sample we already have so the list flips instantly.
        widget?.apply(processes: rank(lastEntries))
    }

    @objc private func sortByCPU(_ sender: Any?) {
        applySort(.cpu)
    }

    @objc private func sortByMemory(_ sender: Any?) {
        applySort(.memory)
    }

    @objc private func toggleAlwaysOnTop(_ sender: NSMenuItem) {
        alwaysOnTop.toggle()
        panel?.level = alwaysOnTop ? .floating : .normal
        panel?.orderFrontRegardless()
        sender.state = alwaysOnTop ? .on : .off
    }

    @objc private func resetFrame(_ sender: Any?) {
        guard let panel = panel else { return }
        userSize = Config.size
        let height = collapsed ? Config.collapsedHeight : userSize.height
        let topLeft = defaultTopLeft()
        panel.setFrame(NSRect(x: topLeft.x, y: topLeft.y - height,
                              width: userSize.width, height: height),
                       display: true)
        updateChevron()
        saveState()
    }

    @objc private func quitApp(_ sender: Any?) {
        NSApp.terminate(nil)
    }
}

// MARK: - Entry point

let application = NSApplication.shared
application.setActivationPolicy(.accessory)   // no Dock icon, no menu bar — set before run()
let appDelegate = AppDelegate()
application.delegate = appDelegate
application.run()
