import Foundation

// How busy the Mac is, and what ClaudeDeck does about it (Settings › Resources). The app samples
// the system every few seconds off the main thread (SystemLoadSampler in the app target); the
// rules are here so they can be tested: the overload triggers (each with its own switch and
// value), the level with hysteresis, the overload "episode" the one notification and the one
// message to the agents hang on, and the throttling decisions for `claudedeck new`, the start
// queue, `claudedeck sim acquire` and the build slots.
//
// The rule is "only prevent freezes": `overloaded` means a real risk of the Mac locking up
// (critical memory pressure, swap growing fast under pressure, too many builds, an extreme
// load or process count). A merely high load average is `busy`, which is informational and holds
// nothing back unless the owner picks "hold new starts" for it.
// Build slots (`claudedeck slot` / `heavy`) are in BuildSlots.swift. Contract: docs/agents.md.

/// ok → busy → overloaded. Comparable in that order.
public enum LoadLevel: String, Codable, Sendable, CaseIterable, Comparable {
    case ok, busy, overloaded

    private var rank: Int {
        switch self {
        case .ok: 0
        case .busy: 1
        case .overloaded: 2
        }
    }

    public static func < (a: LoadLevel, b: LoadLevel) -> Bool { a.rank < b.rank }
}

/// The kernel's memory pressure level (`kern.memorystatus_vm_pressure_level`: 1, 2, 4).
public enum MemoryPressure: String, Codable, Sendable, CaseIterable, Comparable {
    case normal, warning, critical

    public init(kernelLevel: Int) {
        switch kernelLevel {
        case 4...: self = .critical
        case 2, 3: self = .warning
        default: self = .normal
        }
    }

    private var rank: Int {
        switch self {
        case .normal: 0
        case .warning: 1
        case .critical: 2
        }
    }

    public static func < (a: MemoryPressure, b: MemoryPressure) -> Bool { a.rank < b.rank }
}

/// One look at the system.
public struct LoadSample: Codable, Sendable, Equatable {
    public var at: Date
    /// The 1- and 5-minute load averages.
    public var load1: Double
    public var load5: Double
    public var cores: Int
    public var pressure: MemoryPressure
    /// Memory in use (active, wired, compressed) out of the physical memory, 0–100.
    public var memoryUsedPercent: Double
    public var swapUsedBytes: UInt64
    /// Booted simulators (one `launchd_sim` each).
    public var simulators: Int
    /// Compiler and linker processes (swift-frontend, clang, ld, xcodebuild…). One build fans out
    /// one `swift-frontend` per core, so this says little about how many builds run: see `builds`.
    public var compilers: Int
    /// Builds running: build drivers counted once per process tree (`LoadProcesses.count`). The
    /// `compilers` trigger and the busy level use this.
    public var builds: Int
    public var processes: Int
    /// Claude sessions running in ClaudeDeck (filled in by the app).
    public var sessions: Int

    public init(at: Date = Date(), load1: Double, load5: Double = 0, cores: Int, pressure: MemoryPressure = .normal,
                memoryUsedPercent: Double = 0, swapUsedBytes: UInt64 = 0, simulators: Int = 0, compilers: Int = 0,
                builds: Int = 0, processes: Int = 0, sessions: Int = 0) {
        self.at = at
        self.load1 = load1
        self.load5 = load5
        self.cores = max(1, cores)
        self.pressure = pressure
        self.memoryUsedPercent = memoryUsedPercent
        self.swapUsedBytes = swapUsedBytes
        self.simulators = simulators
        self.compilers = compilers
        self.builds = builds
        self.processes = processes
        self.sessions = sessions
    }

    private enum CodingKeys: String, CodingKey {
        case at, load1, load5, cores, pressure, memoryUsedPercent, swapUsedBytes, simulators, compilers, builds, processes, sessions
    }

    /// `builds` is newer: a sample without it (an injected one written before) reads as 0 builds.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(at: try c.decode(Date.self, forKey: .at), load1: try c.decode(Double.self, forKey: .load1),
                  load5: try c.decodeIfPresent(Double.self, forKey: .load5) ?? 0, cores: try c.decode(Int.self, forKey: .cores),
                  pressure: try c.decodeIfPresent(MemoryPressure.self, forKey: .pressure) ?? .normal,
                  memoryUsedPercent: try c.decodeIfPresent(Double.self, forKey: .memoryUsedPercent) ?? 0,
                  swapUsedBytes: try c.decodeIfPresent(UInt64.self, forKey: .swapUsedBytes) ?? 0,
                  simulators: try c.decodeIfPresent(Int.self, forKey: .simulators) ?? 0,
                  compilers: try c.decodeIfPresent(Int.self, forKey: .compilers) ?? 0,
                  builds: try c.decodeIfPresent(Int.self, forKey: .builds) ?? 0,
                  processes: try c.decodeIfPresent(Int.self, forKey: .processes) ?? 0,
                  sessions: try c.decodeIfPresent(Int.self, forKey: .sessions) ?? 0)
    }

    /// The load average per core (1.0: every core busy).
    public var loadPerCore: Double { load1 / Double(max(1, cores)) }
}

/// What can make the Mac `overloaded`. Each has its own switch and value in Settings › Resources.
public enum LoadTrigger: String, Codable, Sendable, CaseIterable {
    /// macOS memory pressure at or above a level (critical by default).
    case pressure
    /// Swap growing by more than N GB within M minutes while memory pressure is warning or worse.
    case swapGrowth = "swap_growth"
    /// Swap in use above N GB (off by default: a big swap on its own is no freeze).
    case swapSize = "swap_size"
    /// More than N builds at once (`LoadSample.builds`; the raw value is kept from when this
    /// counted compiler processes, for `claudedeck load --json` and the phone).
    case compilers
    /// The 1-minute load above N × the cores for M minutes.
    case load
    /// More than N processes.
    case processes
}

/// What `busy` does (Settings › Resources › "Meşgulken").
public enum LoadBusyAction: String, Codable, Sendable, CaseIterable {
    /// Nothing (the default): busy is only shown; only overloaded holds new work.
    case nothing
    /// New work waits: `claudedeck new` and the start queue, `sim acquire`, and
    /// build slots beyond half. Running agents are not told anything and go on.
    case holdStarts = "hold_starts"
}

/// Settings › Resources. Counts left nil follow the core count (`LoadThresholds.resolve`).
public struct LoadSettings: Codable, Sendable, Equatable {
    /// The defaults' generation. Files without it (2), or older, were written with the first
    /// defaults (overloaded at 2 × cores, busy at 1 × cores); a value still equal to those old
    /// defaults is moved to the new one when read, anything else the owner set is kept.
    /// 3: busy held new work by default; a saved "do nothing" moved to "hold new work".
    /// 4: busy is informational again by default (only overloaded holds new work), and a saved
    /// busy action from an older file (forced to "hold new work" by 3) goes back to "do nothing";
    /// the owner can still pick "hold new work". The `compilers` trigger counts builds, not
    /// compiler processes: a saved `maxCompilers` was a process count (12, 30…) that means
    /// nothing as a build count, so it goes back to the default (nil: a third of the cores).
    public static let currentVersion = 4
    public var version = LoadSettings.currentVersion

    /// "Mac yüklüyken ajanları yavaşlat": while overloaded, `claudedeck new`, the start queue and
    /// `claudedeck sim acquire` hold back, and fewer build slots are handed out. On by default.
    public var throttle = true
    /// A notification (Mac and phone) when the Mac becomes overloaded, once per episode.
    public var notify = true

    // Overload triggers.
    public var pressureEnabled = true
    /// Overloaded at this memory pressure or worse (warning or critical).
    public var pressureLevel: MemoryPressure = .critical
    public var swapGrowthEnabled = true
    /// Overloaded when swap grows by more than this many GB within `swapGrowthMinutes` while memory
    /// pressure is warning or worse.
    public var swapGrowthGB: Double = 2
    public var swapGrowthMinutes = 5
    public var swapSizeEnabled = false
    /// Overloaded with more than this many GB of swap in use.
    public var swapSizeGB: Double = 64
    public var compilersEnabled = true
    /// Overloaded with more builds than this at once (nil: a third of the cores, at least 3;
    /// `LoadThresholds.defaultBuilds`). The key keeps its old name.
    public var maxCompilers: Int?
    public var loadEnabled = true
    /// Overloaded once the 1-minute load stays above this many times the core count for
    /// `overloadMinutes`. The default is a freeze-level load (200 on a 20-core Mac).
    public var overloadFactor: Double = 10
    public var overloadMinutes: Double = 3
    public var processesEnabled = true
    /// Overloaded with more processes than this.
    public var maxProcesses = 3000

    /// Busy (informational) above this many times the core count for a minute.
    public var busyFactor: Double = 2
    /// What busy does: nothing (default: only overloaded holds new work) or hold new work.
    public var busyAction: LoadBusyAction = .nothing

    // Limits.
    /// "En fazla açık simülatör": `claudedeck sim acquire` is refused at this many booted
    /// simulators (nil: a fifth of the cores, 2–10; 4 on a 20-core Mac).
    public var maxSimulators: Int?
    /// "Kullanılmayan havuz simülatörlerini sil: N gün sonra": the automatic prune deletes
    /// ClaudeDeck's shut-down, unheld pool simulators unused this many days (0: never; the
    /// per-type bound of cap + 2 still applies). SimulatorPrune.swift.
    public var simulatorPruneDays = SimulatorPrune.defaultDays
    /// "Aynı anda en fazla derleme": build slots (`claudedeck slot` / `heavy`) (nil: a sixth of
    /// the cores, 1–8; 3 on a 20-core Mac).
    public var buildSlots: Int?
    /// Build slots handed out while overloaded (and throttling is on).
    public var overloadedBuildSlots = 1
    /// A slot is released by itself after this many minutes (a command that hangs, a session
    /// that forgot `slot release`).
    public var maxSlotHoldMinutes = 60
    /// The sidebar shows the load row even when the Mac is fine (otherwise only when busy or overloaded).
    public var alwaysShowInSidebar = false

    // Disk (WorktreeCleanup.swift).
    /// Remove finished worktrees under `.claude/worktrees`.
    public var worktreeCleanup = true
    /// A notification (Mac and phone) for the three limits below.
    public var diskNotify = true
    /// Warn at this many worktrees in a project.
    public var maxWorktrees = 3
    /// Warn at this project size.
    public var maxProjectGB = 30
    /// Warn below this much free disk space.
    public var minFreeGB = 60
    public static let worktreeRange = 1...50
    public static let projectGBRange = 5...1000
    public static let freeGBRange = 5...1000

    public static let overloadRange: ClosedRange<Double> = 1...30
    public static let busyRange: ClosedRange<Double> = 0.25...30
    public static let overloadMinutesRange: ClosedRange<Double> = 0.5...30
    /// Builds at once (`maxCompilers`).
    public static let buildRange = 1...64
    public static let processRange = 200...50_000
    public static let swapGBRange: ClosedRange<Double> = 0.5...512
    public static let swapMinutesRange = 1...60
    public static let simulatorRange = 1...40
    public static let slotRange = 1...32
    public static let holdRange = 5...600

    /// The first defaults (version 1), for the migration.
    static let v1OverloadFactor: Double = 2
    static let v1BusyFactor: Double = 1

    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = LoadSettings()
        let savedVersion = (try? c.decodeIfPresent(Int.self, forKey: .version)) ?? 1
        throttle = (try? c.decodeIfPresent(Bool.self, forKey: .throttle)) ?? d.throttle
        notify = (try? c.decodeIfPresent(Bool.self, forKey: .notify)) ?? d.notify
        pressureEnabled = (try? c.decodeIfPresent(Bool.self, forKey: .pressureEnabled)) ?? d.pressureEnabled
        let level = (try? c.decodeIfPresent(MemoryPressure.self, forKey: .pressureLevel)) ?? d.pressureLevel
        pressureLevel = level == .normal ? .warning : level
        swapGrowthEnabled = (try? c.decodeIfPresent(Bool.self, forKey: .swapGrowthEnabled)) ?? d.swapGrowthEnabled
        swapGrowthGB = Self.clamp((try? c.decodeIfPresent(Double.self, forKey: .swapGrowthGB)) ?? d.swapGrowthGB, Self.swapGBRange)
        swapGrowthMinutes = Self.clamp((try? c.decodeIfPresent(Int.self, forKey: .swapGrowthMinutes)) ?? d.swapGrowthMinutes, Self.swapMinutesRange)
        swapSizeEnabled = (try? c.decodeIfPresent(Bool.self, forKey: .swapSizeEnabled)) ?? d.swapSizeEnabled
        swapSizeGB = Self.clamp((try? c.decodeIfPresent(Double.self, forKey: .swapSizeGB)) ?? d.swapSizeGB, Self.swapGBRange)
        compilersEnabled = (try? c.decodeIfPresent(Bool.self, forKey: .compilersEnabled)) ?? d.compilersEnabled
        // Before 4 this was a compiler process count: back to the default.
        maxCompilers = savedVersion < 4 ? nil : (try? c.decodeIfPresent(Int.self, forKey: .maxCompilers))?.map { Self.clamp($0, Self.buildRange) }
        loadEnabled = (try? c.decodeIfPresent(Bool.self, forKey: .loadEnabled)) ?? d.loadEnabled
        var overload = (try? c.decodeIfPresent(Double.self, forKey: .overloadFactor)) ?? d.overloadFactor
        var busy = (try? c.decodeIfPresent(Double.self, forKey: .busyFactor)) ?? d.busyFactor
        if savedVersion < 2 {
            // Unchanged first defaults move to the new ones; values the owner set stay.
            if overload == Self.v1OverloadFactor { overload = d.overloadFactor }
            if busy == Self.v1BusyFactor { busy = d.busyFactor }
        }
        overloadFactor = Self.clamp(overload, Self.overloadRange)
        busyFactor = Self.clamp(busy, Self.busyRange)
        overloadMinutes = Self.clamp((try? c.decodeIfPresent(Double.self, forKey: .overloadMinutes)) ?? d.overloadMinutes, Self.overloadMinutesRange)
        processesEnabled = (try? c.decodeIfPresent(Bool.self, forKey: .processesEnabled)) ?? d.processesEnabled
        maxProcesses = Self.clamp((try? c.decodeIfPresent(Int.self, forKey: .maxProcesses)) ?? d.maxProcesses, Self.processRange)
        let savedBusyAction = (try? c.decodeIfPresent(LoadBusyAction.self, forKey: .busyAction)) ?? d.busyAction
        // Before 4 "hold new work" was forced on everyone (3): back to the new default.
        busyAction = savedVersion < 4 ? d.busyAction : savedBusyAction
        maxSimulators = (try? c.decodeIfPresent(Int.self, forKey: .maxSimulators))?.map { Self.clamp($0, Self.simulatorRange) }
        simulatorPruneDays = Self.clamp((try? c.decodeIfPresent(Int.self, forKey: .simulatorPruneDays)) ?? d.simulatorPruneDays, SimulatorPrune.dayRange)
        buildSlots = (try? c.decodeIfPresent(Int.self, forKey: .buildSlots))?.map { Self.clamp($0, Self.slotRange) }
        overloadedBuildSlots = Self.clamp((try? c.decodeIfPresent(Int.self, forKey: .overloadedBuildSlots)) ?? d.overloadedBuildSlots, Self.slotRange)
        maxSlotHoldMinutes = Self.clamp((try? c.decodeIfPresent(Int.self, forKey: .maxSlotHoldMinutes)) ?? d.maxSlotHoldMinutes, Self.holdRange)
        alwaysShowInSidebar = (try? c.decodeIfPresent(Bool.self, forKey: .alwaysShowInSidebar)) ?? d.alwaysShowInSidebar
        worktreeCleanup = (try? c.decodeIfPresent(Bool.self, forKey: .worktreeCleanup)) ?? d.worktreeCleanup
        diskNotify = (try? c.decodeIfPresent(Bool.self, forKey: .diskNotify)) ?? d.diskNotify
        maxWorktrees = Self.clamp((try? c.decodeIfPresent(Int.self, forKey: .maxWorktrees)) ?? d.maxWorktrees, Self.worktreeRange)
        maxProjectGB = Self.clamp((try? c.decodeIfPresent(Int.self, forKey: .maxProjectGB)) ?? d.maxProjectGB, Self.projectGBRange)
        minFreeGB = Self.clamp((try? c.decodeIfPresent(Int.self, forKey: .minFreeGB)) ?? d.minFreeGB, Self.freeGBRange)
        version = Self.currentVersion
    }

    /// "Varsayılanlara dön": every trigger, value and limit back to its default; the switches
    /// for throttling, the notification and the sidebar row stay as they are.
    public func restoringDefaults() -> LoadSettings {
        var fresh = LoadSettings()
        fresh.throttle = throttle
        fresh.notify = notify
        fresh.alwaysShowInSidebar = alwaysShowInSidebar
        fresh.worktreeCleanup = worktreeCleanup
        fresh.diskNotify = diskNotify
        return fresh
    }

    public func isEnabled(_ trigger: LoadTrigger) -> Bool {
        switch trigger {
        case .pressure: pressureEnabled
        case .swapGrowth: swapGrowthEnabled
        case .swapSize: swapSizeEnabled
        case .compilers: compilersEnabled
        case .load: loadEnabled
        case .processes: processesEnabled
        }
    }

    public mutating func setEnabled(_ trigger: LoadTrigger, _ on: Bool) {
        switch trigger {
        case .pressure: pressureEnabled = on
        case .swapGrowth: swapGrowthEnabled = on
        case .swapSize: swapSizeEnabled = on
        case .compilers: compilersEnabled = on
        case .load: loadEnabled = on
        case .processes: processesEnabled = on
        }
    }

    static func clamp<T: Comparable>(_ value: T, _ range: ClosedRange<T>) -> T { min(max(value, range.lowerBound), range.upperBound) }
}

/// The settings applied to this Mac's core count.
public struct LoadThresholds: Sendable, Equatable {
    public var cores: Int
    public var enabled: Set<LoadTrigger>
    public var pressureLevel: MemoryPressure
    public var swapGrowthBytes: UInt64
    public var swapGrowthWindow: TimeInterval
    public var swapSizeBytes: UInt64
    /// Builds (`LoadSample.builds`, steady).
    public var overloadBuilds: Int
    /// Load averages (absolute, not per core).
    public var overloadLoad: Double
    /// How long the load must stay above `overloadLoad` to count as overloaded.
    public var overloadSustain: TimeInterval
    public var maxProcesses: Int
    public var busyLoad: Double
    /// How long the load must stay above `busyLoad` to count as busy.
    public var busySustain: TimeInterval
    public var busyBuilds: Int
    public var busyAction: LoadBusyAction
    public var maxSimulators: Int
    public var buildSlots: Int
    public var overloadedBuildSlots: Int
    public var maxSlotHold: TimeInterval

    /// Leaving a level needs the numbers this far under its threshold…
    public static let exitMargin = 0.8
    /// …for this long (overloaded → lower, busy → ok).
    public static let overloadCalm: TimeInterval = 60
    public static let busyCalm: TimeInterval = 30

    /// A third of the cores, at least 3 (7 on a 20-core Mac): each build already spreads over every core.
    public static func defaultBuilds(cores: Int) -> Int { max(3, Int((Double(cores) / 3).rounded())) }
    /// Slim simulators (simslim, SimSlim.swift) use a fraction of the memory: half again as many (4 → 6).
    public static func defaultSimulators(cores: Int, slim: Bool = false) -> Int {
        let base = min(10, max(2, cores / 5))
        return slim ? base + base / 2 : base
    }
    public static func defaultBuildSlots(cores: Int) -> Int { min(8, max(1, cores / 6)) }

    /// `slim`: sim acquire slims its simulators (setting on, simslim installed). It raises only the
    /// default simulator cap; a cap the owner set stays.
    public static func resolve(_ settings: LoadSettings, cores: Int, slim: Bool = false) -> LoadThresholds {
        let cores = max(1, cores)
        let builds = settings.maxCompilers ?? defaultBuilds(cores: cores)
        let slots = settings.buildSlots ?? defaultBuildSlots(cores: cores)
        return LoadThresholds(cores: cores, enabled: Set(LoadTrigger.allCases.filter { settings.isEnabled($0) }),
                              pressureLevel: settings.pressureLevel,
                              swapGrowthBytes: UInt64(settings.swapGrowthGB * 1_073_741_824),
                              swapGrowthWindow: TimeInterval(settings.swapGrowthMinutes * 60),
                              swapSizeBytes: UInt64(settings.swapSizeGB * 1_073_741_824),
                              overloadBuilds: builds,
                              overloadLoad: settings.overloadFactor * Double(cores),
                              overloadSustain: settings.overloadMinutes * 60,
                              maxProcesses: settings.maxProcesses,
                              busyLoad: min(settings.busyFactor, settings.overloadFactor) * Double(cores),
                              busySustain: 60,
                              busyBuilds: max(1, builds / 2),
                              busyAction: settings.busyAction,
                              maxSimulators: settings.maxSimulators ?? defaultSimulators(cores: cores, slim: slim),
                              buildSlots: slots,
                              overloadedBuildSlots: min(settings.overloadedBuildSlots, slots),
                              maxSlotHold: TimeInterval(settings.maxSlotHoldMinutes * 60))
    }
}

/// One overload trigger right now: its switch, threshold, the live value and whether it fires.
/// Settings, the load tab and `claudedeck load --json` all show these.
public struct LoadTriggerState: Codable, Sendable, Equatable, Identifiable {
    public var trigger: LoadTrigger
    public var enabled: Bool
    /// In `unit`: "pressure" (0 normal, 1 warning, 2 critical), "gb", "builds", "processes", "per_core".
    public var threshold: Double
    public var current: Double
    public var unit: String
    /// Above the threshold now (for `load`: for long enough), and enabled.
    public var firing: Bool
    /// The swap growth window, or how long the load must last, in minutes (nil for the others).
    public var minutes: Double?
    /// For `load`: how long it has been above the threshold, in seconds.
    public var aboveFor: Double?

    public var id: LoadTrigger { trigger }

    public init(trigger: LoadTrigger, enabled: Bool, threshold: Double, current: Double, unit: String, firing: Bool,
                minutes: Double? = nil, aboveFor: Double? = nil) {
        self.trigger = trigger
        self.enabled = enabled
        self.threshold = threshold
        self.current = current
        self.unit = unit
        self.firing = firing
        self.minutes = minutes
        self.aboveFor = aboveFor
    }

    /// English, for `claudedeck load`: "builds > 7 (now 2)".
    public var text: String {
        switch trigger {
        case .pressure:
            return "memory pressure >= \(Self.pressureName(threshold)) (now \(Self.pressureName(current)))"
        case .swapGrowth:
            return String(format: "swap +%.1f GB in %.0f min under pressure (now +%.1f)", threshold, minutes ?? 0, current)
        case .swapSize:
            return String(format: "swap > %.1f GB (now %.1f)", threshold, current)
        case .compilers:
            return "builds > \(Int(threshold)) (now \(Int(current)))"
        case .load:
            return String(format: "load > %.1f x cores for %.1f min (now %.2f)", threshold, minutes ?? 0, current)
        case .processes:
            return "processes > \(Int(threshold)) (now \(Int(current)))"
        }
    }

    static func pressureValue(_ p: MemoryPressure) -> Double {
        switch p {
        case .normal: 0
        case .warning: 1
        case .critical: 2
        }
    }

    static func pressureName(_ value: Double) -> String {
        value >= 2 ? "critical" : value >= 1 ? "warning" : "normal"
    }
}

/// What changed with a sample.
public enum LoadEvent: Equatable, Sendable {
    case level(from: LoadLevel, to: LoadLevel)
    /// The Mac became overloaded: the one notification and agent message of this episode go out.
    case episodeStarted(Int)
    /// Back to ok.
    case episodeEnded(Int)
}

/// The level, with hysteresis, and the overload episode.
///
/// - overloaded: any enabled trigger fires (`LoadTriggerState`). It ends once none fires and the
///   numbers have stayed under `exitMargin` of their thresholds for `overloadCalm`.
/// - busy (new work waits, `LoadBusyAction`): the load above `busyLoad` for `busySustain`, memory
///   pressure warning or worse, or more steady builds (`steadyBuilds`) than `busyBuilds`. It ends once all of that has been clear (load
///   under `exitMargin` of `busyLoad`) for `busyCalm`. Booted simulators never make the Mac busy:
///   their cap only refuses `sim acquire`.
/// - Throttling follows the level (`LoadThrottle`): it ends as soon as the level leaves
///   overloaded. An episode starts when the level becomes overloaded and ends only when it is back
///   to ok, so a Mac swinging between busy and overloaded gets one notification and one message.
public struct LoadMonitor: Sendable, Equatable {
    public private(set) var level: LoadLevel = .ok
    /// In an overload episode (from overloaded until back to ok).
    public private(set) var inEpisode = false
    public private(set) var episode = 0
    public private(set) var samples: [LoadSample] = []
    /// The triggers as of the latest sample.
    public private(set) var triggers: [LoadTriggerState] = []
    /// Kept for the charts: 60 minutes at one sample every 12 seconds.
    public static let keep = 300

    private var highLoadSince: Date?
    private var busyLoadSince: Date?
    /// Since when the level's exit condition holds (overloaded: nothing fires and the numbers are
    /// under the exit margin; busy: busy is clear). Reset by a sample that breaks it.
    public private(set) var calmSince: Date?
    /// Overloaded and calm: the level it will move to once `overloadCalm` has passed.
    public private(set) var exitTarget: LoadLevel?
    /// Overloaded, nothing fires, but a number is still within the exit margin (why it stays).
    public private(set) var exitBlockedBy: String?
    /// The latest sample at which an overload trigger fired, and which ones.
    public private(set) var lastFiredAt: Date?
    public private(set) var lastFired: [LoadTrigger] = []

    public init() {}

    public var latest: LoadSample? { samples.last }
    /// Overloaded right now: throttling applies (when on).
    public var overloaded: Bool { level == .overloaded }
    /// The triggers firing now.
    public var fired: [LoadTrigger] { triggers.filter(\.firing).map(\.trigger) }

    /// Overloaded and calm: the seconds until the level leaves overloaded (0 when due at the next
    /// sample). Nil otherwise.
    public func exitSecondsLeft(now: Date) -> TimeInterval? {
        guard level == .overloaded, let calmSince else { return nil }
        return max(0, LoadThresholds.overloadCalm - now.timeIntervalSince(calmSince))
    }

    /// The level as of `now`: `level`, except that an overloaded level whose calm period has
    /// already run out counts as its exit target even before the next sample arrives, so a
    /// sampler that stalls (App Nap, a hidden app) never leaves the Mac stuck at overloaded.
    public func effectiveLevel(now: Date) -> LoadLevel {
        if level == .overloaded, let exitTarget, let left = exitSecondsLeft(now: now), left <= 0 { return exitTarget }
        return level
    }

    /// Why overloaded holds while nothing fires (nil when it doesn't apply).
    static func exitBlock(_ sample: LoadSample, thresholds t: LoadThresholds) -> String? {
        let m = LoadThresholds.exitMargin
        if t.enabled.contains(.load), sample.load1 >= t.overloadLoad * m {
            return String(format: "load %.1f not yet under %.1f (exit margin)", sample.load1, t.overloadLoad * m)
        }
        let processes = Double(t.maxProcesses) * (1 - (1 - m) / 2)
        if t.enabled.contains(.processes), Double(sample.processes) >= processes {
            return "processes \(sample.processes) not yet under \(Int(processes)) (exit margin)"
        }
        return nil
    }

    /// Samples the build count is smoothed over.
    public static let buildWindow = 3

    /// The build count the rules use: the median of the latest `buildWindow` samples. Builds last
    /// minutes, but a short one (a lone `swiftc`, a link some tool runs) shows in one sample only;
    /// a build has to last about half a minute to count.
    public static func steadyBuilds(_ sample: LoadSample, history: [LoadSample]) -> Int {
        let recent = (history.suffix(buildWindow - 1).filter { $0.at <= sample.at && sample.at.timeIntervalSince($0.at) <= 60 }
                      .map(\.builds) + [sample.builds]).sorted()
        return recent[(recent.count - 1) / 2] // the lower middle (of two samples, the smaller)
    }

    /// The triggers for `sample` given the samples before it and since when the load is high.
    public static func evaluate(_ sample: LoadSample, history: [LoadSample], highLoadSince: Date?,
                                thresholds t: LoadThresholds) -> [LoadTriggerState] {
        let gb = 1_073_741_824.0
        var list: [LoadTriggerState] = []
        let pressure = LoadTriggerState.pressureValue(sample.pressure)
        list.append(.init(trigger: .pressure, enabled: t.enabled.contains(.pressure),
                          threshold: LoadTriggerState.pressureValue(t.pressureLevel), current: pressure, unit: "pressure",
                          firing: t.enabled.contains(.pressure) && sample.pressure >= t.pressureLevel))
        let window = history.filter { sample.at.timeIntervalSince($0.at) <= t.swapGrowthWindow && $0.at <= sample.at }
        let lowest = (window.map(\.swapUsedBytes) + [sample.swapUsedBytes]).min() ?? sample.swapUsedBytes
        let growth = sample.swapUsedBytes > lowest ? sample.swapUsedBytes - lowest : 0
        list.append(.init(trigger: .swapGrowth, enabled: t.enabled.contains(.swapGrowth), threshold: Double(t.swapGrowthBytes) / gb,
                          current: Double(growth) / gb, unit: "gb",
                          firing: t.enabled.contains(.swapGrowth) && growth > t.swapGrowthBytes && sample.pressure >= .warning,
                          minutes: t.swapGrowthWindow / 60))
        list.append(.init(trigger: .swapSize, enabled: t.enabled.contains(.swapSize), threshold: Double(t.swapSizeBytes) / gb,
                          current: Double(sample.swapUsedBytes) / gb, unit: "gb",
                          firing: t.enabled.contains(.swapSize) && sample.swapUsedBytes > t.swapSizeBytes))
        let builds = steadyBuilds(sample, history: history)
        list.append(.init(trigger: .compilers, enabled: t.enabled.contains(.compilers), threshold: Double(t.overloadBuilds),
                          current: Double(builds), unit: "builds",
                          // Many builds on a Mac that copes are no freeze risk: they count only together
                          // with a busy load or memory pressure.
                          firing: t.enabled.contains(.compilers) && builds > t.overloadBuilds
                              && (sample.load1 > t.busyLoad || sample.pressure >= .warning)))
        let above = highLoadSince.map { sample.at.timeIntervalSince($0) }
        list.append(.init(trigger: .load, enabled: t.enabled.contains(.load), threshold: t.overloadLoad / Double(t.cores),
                          current: sample.loadPerCore, unit: "per_core",
                          firing: t.enabled.contains(.load) && (above.map { $0 >= t.overloadSustain } ?? false),
                          minutes: t.overloadSustain / 60, aboveFor: above))
        list.append(.init(trigger: .processes, enabled: t.enabled.contains(.processes), threshold: Double(t.maxProcesses),
                          current: Double(sample.processes), unit: "processes",
                          firing: t.enabled.contains(.processes) && sample.processes > t.maxProcesses))
        return list
    }

    /// Every enabled trigger well under its threshold (the exit margin), so overloaded may end.
    static func clearWithMargin(_ sample: LoadSample, triggers: [LoadTriggerState], thresholds t: LoadThresholds) -> Bool {
        !triggers.contains(where: \.firing) && exitBlock(sample, thresholds: t) == nil
    }

    @discardableResult
    public mutating func add(_ sample: LoadSample, thresholds t: LoadThresholds) -> [LoadEvent] {
        let history = samples
        samples.append(sample)
        if samples.count > Self.keep { samples.removeFirst(samples.count - Self.keep) }

        if sample.load1 > t.overloadLoad {
            if highLoadSince == nil { highLoadSince = sample.at }
        } else {
            highLoadSince = nil
        }
        if sample.load1 > t.busyLoad {
            if busyLoadSince == nil { busyLoadSince = sample.at }
        } else {
            busyLoadSince = nil
        }
        triggers = Self.evaluate(sample, history: history, highLoadSince: highLoadSince, thresholds: t)
        let overloadedNow = triggers.contains(where: \.firing)
        if overloadedNow {
            lastFiredAt = sample.at
            lastFired = fired
        }
        let busyLoad = busyLoadSince.map { sample.at.timeIntervalSince($0) >= t.busySustain } ?? false
        let busyNow = busyLoad || sample.pressure >= .warning || Self.steadyBuilds(sample, history: history) > t.busyBuilds
        let overloadClear = Self.clearWithMargin(sample, triggers: triggers, thresholds: t)
        let busyClear = !busyNow && sample.load1 < t.busyLoad * LoadThresholds.exitMargin

        let previous = level
        var next = level
        switch level {
        case .ok:
            next = overloadedNow ? .overloaded : busyNow ? .busy : .ok
            calmSince = nil
        case .busy:
            if overloadedNow {
                next = .overloaded
                calmSince = nil
            } else if busyClear {
                if calmSince == nil { calmSince = sample.at }
                if sample.at.timeIntervalSince(calmSince!) >= LoadThresholds.busyCalm { next = .ok }
            } else {
                calmSince = nil
            }
        case .overloaded:
            if overloadClear {
                if calmSince == nil { calmSince = sample.at }
                if sample.at.timeIntervalSince(calmSince!) >= LoadThresholds.overloadCalm {
                    // Straight to ok only when busy is clear as well.
                    next = busyClear ? .ok : .busy
                }
            } else {
                calmSince = nil
            }
        }
        if next != previous { calmSince = nil }
        level = next
        exitTarget = next == .overloaded && calmSince != nil ? (busyClear ? .ok : .busy) : nil
        exitBlockedBy = next == .overloaded && !overloadedNow ? Self.exitBlock(sample, thresholds: t) : nil

        var events: [LoadEvent] = []
        if next != previous { events.append(.level(from: previous, to: next)) }
        if next == .overloaded, !inEpisode {
            inEpisode = true
            episode += 1
            events.append(.episodeStarted(episode))
        } else if next == .ok, inEpisode {
            inEpisode = false
            events.append(.episodeEnded(episode))
        }
        return events
    }
}

/// What makes the Mac busy, for the notification ("11 simülatör açık, 3 derleme, 37 oturum").
public enum LoadContributor: Equatable, Sendable {
    case simulators(Int)
    /// Builds running (`LoadSample.builds`).
    case builds(Int)
    case sessions(Int)
    case memory(MemoryPressure)
    case swap(UInt64)
    case processes(Int)
    case load(Double, cores: Int)

    /// The worst first: what stands out against its threshold, then the sessions, then the load.
    public static func of(_ sample: LoadSample, thresholds t: LoadThresholds) -> [LoadContributor] {
        var list: [LoadContributor] = []
        if sample.simulators > 0, sample.simulators >= max(2, t.maxSimulators / 2) { list.append(.simulators(sample.simulators)) }
        if sample.builds > t.busyBuilds { list.append(.builds(sample.builds)) }
        if sample.sessions > 0 { list.append(.sessions(sample.sessions)) }
        if sample.pressure != .normal { list.append(.memory(sample.pressure)) }
        if sample.pressure != .normal, sample.swapUsedBytes >= 1 << 30 { list.append(.swap(sample.swapUsedBytes)) }
        if sample.processes > t.maxProcesses * 3 / 4 { list.append(.processes(sample.processes)) }
        list.append(.load(sample.load1, cores: sample.cores))
        return list
    }

    /// English, for `claudedeck load` and the log.
    public var text: String {
        switch self {
        case .simulators(let n): "\(n) simulators booted"
        case .builds(let n): "\(n) build\(n == 1 ? "" : "s")"
        case .sessions(let n): "\(n) Claude sessions"
        case .memory(let pressure): "memory pressure \(pressure.rawValue)"
        case .swap(let bytes): String(format: "swap %.1f GB", Double(bytes) / 1_073_741_824)
        case .processes(let n): "\(n) processes"
        case .load(let load, let cores): String(format: "load %.0f on %d cores", load, cores)
        }
    }
}

/// Throttling (Settings › Resources › "Mac yüklüyken ajanları yavaşlat"). Everything follows the
/// level as it is now: holding back ends as soon as the Mac leaves overloaded.
public enum LoadThrottle {
    public enum Start: Equatable, Sendable {
        case allow
        /// `429 overloaded`.
        case refuse
        /// `new --queue`: queued, started once the Mac is no longer overloaded.
        case queue
    }

    /// New starts (`claudedeck new`, the start queue) wait: while overloaded, and while busy only
    /// when the owner chose "hold new starts" for busy.
    public static func holdsStarts(level: LoadLevel, busyAction: LoadBusyAction, enabled: Bool) -> Bool {
        guard enabled else { return false }
        switch level {
        case .overloaded: return true
        case .busy: return busyAction == .holdStarts
        case .ok: return false
        }
    }

    /// `claudedeck new`.
    public static func start(level: LoadLevel, busyAction: LoadBusyAction, enabled: Bool, queue: Bool) -> Start {
        guard holdsStarts(level: level, busyAction: busyAction, enabled: enabled) else { return .allow }
        return queue ? .queue : .refuse
    }

    /// The start queue drains whenever starts aren't held.
    public static func drains(level: LoadLevel, busyAction: LoadBusyAction, enabled: Bool) -> Bool {
        !holdsStarts(level: level, busyAction: busyAction, enabled: enabled)
    }

    public enum Simulator: Equatable, Sendable {
        case allow
        /// `429 overloaded`.
        case overloaded
        /// `429 busy`: busy holds new work (`LoadBusyAction.holdStarts`).
        case busy
        /// `429 too_many_booted`: `maxSimulators` would be exceeded.
        case tooManyBooted
    }

    /// `claudedeck sim acquire` for `wanted` devices with `booted` simulators running: refused
    /// while overloaded or busy holding new work (with throttling on), and whenever the cap would
    /// be exceeded.
    public static func simulator(level: LoadLevel, busyAction: LoadBusyAction = .nothing, enabled: Bool, booted: Int, wanted: Int,
                                 max: Int) -> Simulator {
        if enabled, level == .overloaded { return .overloaded }
        if enabled, level == .busy, busyAction == .holdStarts { return .busy }
        return booted + wanted > max ? .tooManyBooted : .allow
    }

    /// Build slots handed out right now (with throttling on): the overloaded count while
    /// overloaded, half the full count rounded up (more than the overloaded count when the full
    /// count allows it) while busy holds new work, the full count otherwise.
    public static func slotCapacity(_ t: LoadThresholds, level: LoadLevel, enabled: Bool) -> Int {
        let overloaded = max(1, min(t.overloadedBuildSlots, t.buildSlots))
        guard enabled else { return max(1, t.buildSlots) }
        switch level {
        case .overloaded: return overloaded
        case .busy where t.busyAction == .holdStarts:
            return max(overloaded, min(t.buildSlots, max(overloaded + 1, (t.buildSlots + 1) / 2)))
        default: return max(1, t.buildSlots)
        }
    }
}

/// One process for counting: its pid, parent and short name (`pbsi_comm`, at most 16 characters).
public struct LoadProcess: Sendable, Equatable {
    public var pid: Int32
    public var ppid: Int32
    public var name: String
    public init(pid: Int32, ppid: Int32, name: String) {
        self.pid = pid
        self.ppid = ppid
        self.name = name
    }
}

/// Counting processes by name and builds by process tree.
///
/// A build is one running build driver, however many compiler processes it fans out (an
/// `xcodebuild` runs one `swift-frontend` per core):
/// - `xcodebuild` and `swift-build` always count (also while resolving packages or running tests);
/// - `swiftc`/`swift-driver`/`clang`/`clang++` count when started on their own (`swiftc a.swift`);
/// - the Xcode build service (`SWBBuildService`, older `XCBBuildService`: builds started in
///   Xcode.app, where there is no `xcodebuild`), `swift test`/`swift run` (`swift-test`, `swift-run`),
///   `cmake`, `make` and `ninja` count only while compiler processes run under them (the build
///   service stays alive idle; `swift test` goes on running the tests);
/// - every one of these counts only when no ancestor is one of them, so `xcodebuild →
///   SWBBuildService → swift-frontend × 20` is one build;
/// - a compiler process with none of them above it counts once per parent (a tool that runs
///   `clang` or `ld` directly).
/// Gradle and the Kotlin daemon are not counted: they run as `java` and compile inside the JVM,
/// so neither their name nor their child processes say whether they are building.
public enum LoadProcesses {
    /// One per booted simulator.
    public static let simulatorNames: Set<String> = ["launchd_sim"]
    /// Compilers, linkers and the build drivers that run them (the compiler process count).
    public static let compilerNames: Set<String> = ["swift-frontend", "swiftc", "swift-driver", "clang", "clang++", "cc1", "cc1plus",
                                                    "ld", "ld64", "ld-prime", "xcodebuild", "swift-build", "ibtool", "actool",
                                                    "kotlin-daemon"]
    /// Build drivers that are a build whenever they run.
    public static let driverNames: Set<String> = ["xcodebuild", "swift-build"]
    /// Compiler drivers: a build when started on their own (no build driver above them).
    public static let compilerDriverNames: Set<String> = ["swiftc", "swift-driver", "clang", "clang++"]
    /// Long-lived build services and make tools: a build only while compilers run under them.
    public static let coordinatorNames: Set<String> = ["SWBBuildService", "XCBBuildService", "swift-test", "swift-run", "swift-package",
                                                       "cmake", "make", "gmake", "ninja"]

    /// How far up a process tree is followed (a guard against a broken table).
    static let maxDepth = 64

    public struct Counts: Sendable, Equatable {
        public var simulators: Int
        /// Compiler and linker processes.
        public var compilers: Int
        /// Builds (see `LoadProcesses`).
        public var builds: Int
        public var processes: Int
    }

    /// Booted simulators only, from names.
    public static func simulators(_ names: [String]) -> Int { names.reduce(0) { $0 + (simulatorNames.contains($1) ? 1 : 0) } }

    public static func count(_ processes: [LoadProcess]) -> Counts {
        var byPid: [Int32: LoadProcess] = [:]
        byPid.reserveCapacity(processes.count)
        for process in processes { byPid[process.pid] = process }
        let buildish = driverNames.union(compilerDriverNames).union(coordinatorNames)

        /// The topmost build driver, compiler driver or coordinator at or above `process`.
        func topBuildAncestor(of process: LoadProcess) -> LoadProcess? {
            var top: LoadProcess? = buildish.contains(process.name) ? process : nil
            var seen: Set<Int32> = [process.pid]
            var parent = process.ppid
            for _ in 0..<maxDepth {
                guard parent > 1, !seen.contains(parent), let next = byPid[parent] else { break }
                seen.insert(parent)
                if buildish.contains(next.name) { top = next }
                parent = next.ppid
            }
            return top
        }

        var simulators = 0, compilers = 0
        // A build is identified by its root: a driver's pid, or "parent of" a lone compiler process.
        var roots: Set<Int64> = []
        for process in processes {
            if simulatorNames.contains(process.name) {
                simulators += 1
                continue
            }
            let isCompiler = compilerNames.contains(process.name)
            if isCompiler { compilers += 1 }
            guard isCompiler || driverNames.contains(process.name) else { continue }
            if let top = topBuildAncestor(of: process) {
                // A coordinator counts through the compilers under it, never on its own (it isn't
                // a compiler name, so it only gets here as someone's ancestor).
                roots.insert(Int64(top.pid))
            } else {
                // A compiler process nothing build-like started: one build per parent.
                roots.insert(-Int64(process.ppid) - 1)
            }
        }
        return Counts(simulators: simulators, compilers: compilers, builds: roots.count, processes: processes.count)
    }
}

/// `GET /v1/cli/load` (`claudedeck load`).
public struct SessionCLILoad: Encodable, Sendable, Equatable {
    public struct Slot: Encodable, Sendable, Equatable {
        public var id: String
        public var session: UUID
        public var sessionName: String?
        public var label: String?
        public var since: Date
        public init(id: String, session: UUID, sessionName: String?, label: String?, since: Date) {
            self.id = id
            self.session = session
            self.sessionName = sessionName
            self.label = label
            self.since = since
        }
    }

    /// The limits in force (Settings › Resources).
    public struct Limits: Encodable, Sendable, Equatable {
        public var buildSlots: Int
        public var buildSlotsOverloaded: Int
        public var maxSimulators: Int
        public var maxStartedSessions: Int
        public var runningStartedSessions: Int
        public init(buildSlots: Int, buildSlotsOverloaded: Int, maxSimulators: Int, maxStartedSessions: Int, runningStartedSessions: Int) {
            self.buildSlots = buildSlots
            self.buildSlotsOverloaded = buildSlotsOverloaded
            self.maxSimulators = maxSimulators
            self.maxStartedSessions = maxStartedSessions
            self.runningStartedSessions = runningStartedSessions
        }
    }

    public var level: String
    /// Something is held back right now (new starts; while overloaded also simulators and builds).
    public var throttled: Bool
    public var throttle: Bool
    /// New starts (`new`, the start queue) wait right now.
    public var holdsStarts: Bool
    /// What busy does: `nothing` or `hold_starts`.
    public var busyAction: String
    public var load1: Double
    public var load5: Double
    public var cores: Int
    public var loadPerCore: Double
    public var memoryPressure: String
    public var memoryUsedPercent: Double
    public var swapUsedMB: Int
    public var simulators: Int
    public var maxSimulators: Int
    /// Builds running now (`LoadSample.builds`) and the overload limit for them (the `compilers`
    /// trigger, which uses the steady count).
    public var builds: Int
    public var maxBuilds: Int
    /// Compiler and linker processes running now (one build runs many).
    public var compilerProcesses: Int
    /// The same as `builds` / `maxBuilds`: these counted compiler processes before builds were
    /// counted, and stay so older scripts comparing the two keep working.
    public var compilers: Int
    public var maxCompilers: Int
    public var processes: Int
    public var sessions: Int
    public var buildSlots: Int
    public var slotsAvailable: Int
    public var slotsWaiting: Int
    public var slots: [Slot]
    public var sampledAt: Date?
    public var contributors: [String]
    /// Every overload trigger with its switch, threshold, live value and whether it fires.
    public var triggers: [LoadTriggerState]
    /// The triggers firing now (`compilers`, `load`, …).
    public var fired: [String]
    public var limits: Limits
    /// Per-session use (CPU and memory of each Claude session with its child processes), the
    /// heaviest first; nil when not measured.
    public var top: [LoadTopEntry]?
    /// The same summed per project.
    public var topProjects: [LoadTopEntry]?

    public init(level: LoadLevel, settings: LoadSettings, sample: LoadSample?, thresholds: LoadThresholds, triggers: [LoadTriggerState],
                capacity: Int, slots: [Slot], waiting: Int, maxStartedSessions: Int = SessionCLI.maxRunningStarted,
                runningStartedSessions: Int = 0, top: [LoadTopEntry]? = nil, topProjects: [LoadTopEntry]? = nil) {
        self.level = level.rawValue
        throttle = settings.throttle
        holdsStarts = LoadThrottle.holdsStarts(level: level, busyAction: settings.busyAction, enabled: settings.throttle)
        throttled = holdsStarts
        busyAction = settings.busyAction.rawValue
        load1 = ((sample?.load1 ?? 0) * 100).rounded() / 100
        load5 = ((sample?.load5 ?? 0) * 100).rounded() / 100
        cores = sample?.cores ?? thresholds.cores
        loadPerCore = ((sample?.loadPerCore ?? 0) * 100).rounded() / 100
        memoryPressure = (sample?.pressure ?? .normal).rawValue
        memoryUsedPercent = ((sample?.memoryUsedPercent ?? 0) * 10).rounded() / 10
        swapUsedMB = Int((sample?.swapUsedBytes ?? 0) / 1_048_576)
        simulators = sample?.simulators ?? 0
        maxSimulators = thresholds.maxSimulators
        builds = sample?.builds ?? 0
        maxBuilds = thresholds.overloadBuilds
        compilerProcesses = sample?.compilers ?? 0
        compilers = builds
        maxCompilers = maxBuilds
        processes = sample?.processes ?? 0
        sessions = sample?.sessions ?? 0
        buildSlots = capacity
        slotsAvailable = max(0, capacity - slots.count)
        slotsWaiting = waiting
        self.slots = slots
        sampledAt = sample?.at
        contributors = sample.map { LoadContributor.of($0, thresholds: thresholds).map(\.text) } ?? []
        self.triggers = triggers.map { state in
            var rounded = state
            rounded.current = (state.current * 100).rounded() / 100
            rounded.threshold = (state.threshold * 100).rounded() / 100
            rounded.aboveFor = state.aboveFor.map { $0.rounded() }
            return rounded
        }
        fired = triggers.filter(\.firing).map(\.trigger.rawValue)
        limits = Limits(buildSlots: thresholds.buildSlots, buildSlotsOverloaded: thresholds.overloadedBuildSlots,
                        maxSimulators: thresholds.maxSimulators, maxStartedSessions: maxStartedSessions,
                        runningStartedSessions: runningStartedSessions)
        self.top = top
        self.topProjects = topProjects
    }

    public var text: String { text(detail: false) }

    public func text(detail: Bool, now: Date = Date()) -> String {
        var lines: [String] = []
        let note: String
        switch level {
        case LoadLevel.overloaded.rawValue:
            note = throttle ? " (calming down: new sessions and simulators wait, \(buildSlots) build slot\(buildSlots == 1 ? "" : "s"), agents asked once to put heavy work off)" : ""
        case LoadLevel.busy.rawValue:
            note = holdsStarts ? " (new work waits: new sessions, simulators and builds beyond \(buildSlots) slot\(buildSlots == 1 ? "" : "s"); running agents go on)"
                : " (informational: nothing is held back)"
        default:
            note = ""
        }
        lines.append("level: \(level)\(note)")
        guard sampledAt != nil else {
            lines.append("no sample yet")
            return lines.joined(separator: "\n")
        }
        if let exitLine { lines.append(exitLine) }
        if let sampleAge, sampleAge > 36 { lines.append("sample: \(sampleAge) s old (the sampler has stalled)") }
        lines.append(String(format: "load: %.1f on %d cores (%.2f per core), 5 min %.1f", load1, cores, loadPerCore, load5))
        lines.append(String(format: "memory: %.0f%% used, pressure %@, swap %d MB", memoryUsedPercent, memoryPressure, swapUsedMB))
        lines.append("simulators: \(simulators) booted (sim acquire allows \(maxSimulators))")
        let steady = triggers.first { $0.trigger == .compilers }.map { Int($0.current) } ?? builds
        lines.append("builds: \(builds) now" + (steady != builds ? ", \(steady) steady (median of the last \(LoadMonitor.buildWindow) samples)" : "")
                     + ", \(compilerProcesses) compiler process\(compilerProcesses == 1 ? "" : "es")")
        lines.append("sessions: \(sessions) Claude sessions (\(limits.runningStartedSessions)/\(limits.maxStartedSessions) agent-started), \(processes) processes")
        lines.append("build slots: \(slots.count)/\(buildSlots) used" + (slotsWaiting > 0 ? ", \(slotsWaiting) waiting" : "")
                     + (buildSlots != limits.buildSlots ? " (\(limits.buildSlots) when not overloaded)" : ""))
        for slot in slots {
            let minutes = Int(now.timeIntervalSince(slot.since) / 60)
            lines.append("  \(slot.id)  \(slot.sessionName ?? String(slot.session.uuidString.prefix(8)))  \(minutes)m" + (slot.label.map { "  \($0)" } ?? ""))
        }
        lines.append("overloaded when:")
        for state in triggers {
            let mark = !state.enabled ? "off " : state.firing ? "FIRE" : "ok  "
            lines.append("  \(mark) \(state.text)")
        }
        if detail {
            if let top, !top.isEmpty {
                lines.append("top sessions (CPU, memory, processes):")
                for entry in top.prefix(15) { lines.append("  " + entry.line) }
            } else {
                lines.append("top sessions: not measured")
            }
            if let topProjects, !topProjects.isEmpty {
                lines.append("top projects:")
                for entry in topProjects.prefix(10) { lines.append("  " + entry.line) }
            }
            if let bootedSimulators, !bootedSimulators.isEmpty {
                lines.append("booted simulators (memory, simslim):")
                for sim in bootedSimulators { lines.append("  " + sim.line) }
            }
        }
        return lines.joined(separator: "\n")
    }

    /// `--detail` / `--json`: each booted simulator with its memory and simslim state; nil when
    /// not read. Set after init (keeps the initializer other code calls unchanged).
    public var bootedSimulators: [LoadSimulator]?

    /// Overloaded while nothing fires: the seconds until it ends (`exitIn`), or what still holds it
    /// (`exitBlockedBy`), and the last triggers that fired. Set with `explainExit`; nil otherwise.
    public var exitIn: Int?
    public var exitBlockedBy: String?
    public var lastFired: [String]?
    public var lastFiredAgo: Int?
    /// How old the sample behind these numbers is, in seconds.
    public var sampleAge: Int?

    /// Fills the exit fields from the monitor, so an overloaded level with nothing firing says why.
    public mutating func explainExit(_ monitor: LoadMonitor, now: Date = Date()) {
        sampleAge = monitor.latest.map { max(0, Int(now.timeIntervalSince($0.at).rounded())) }
        guard level == LoadLevel.overloaded.rawValue, fired.isEmpty else { return }
        exitIn = monitor.exitSecondsLeft(now: now).map { Int($0.rounded(.up)) }
        exitBlockedBy = monitor.exitBlockedBy
        if let at = monitor.lastFiredAt {
            lastFired = monitor.lastFired.map(\.rawValue)
            lastFiredAgo = max(0, Int(now.timeIntervalSince(at).rounded()))
        }
    }

    /// The `exiting: …` line under `level:` (nil unless overloaded with nothing firing).
    var exitLine: String? {
        guard level == LoadLevel.overloaded.rawValue, fired.isEmpty else { return nil }
        var why: String
        if let exitIn {
            why = "exiting: \(exitIn) s left (nothing fires; calm for \(Int(LoadThresholds.overloadCalm)) s ends it)"
        } else if let exitBlockedBy {
            why = "exit held: \(exitBlockedBy)"
        } else {
            why = "exiting: waits for the next sample"
        }
        if let lastFired, let lastFiredAgo, !lastFired.isEmpty {
            why += "; last fired \(lastFiredAgo) s ago: \(lastFired.joined(separator: ", "))"
        }
        return why
    }
}

/// A booted simulator in `claudedeck load --detail`.
public struct LoadSimulator: Encodable, Sendable, Equatable {
    public var udid: String
    public var name: String
    /// The holding session's name; nil: not held by ClaudeDeck.
    public var holder: String?
    public var memoryBytes: UInt64?
    /// "slim 109/173", "stock"; nil without simslim.
    public var slim: String?

    public init(udid: String, name: String, holder: String?, memoryBytes: UInt64?, slim: String?) {
        self.udid = udid
        self.name = name
        self.holder = holder
        self.memoryBytes = memoryBytes
        self.slim = slim
    }

    public var line: String {
        let memory = memoryBytes.map { String(format: "%.1f GB", Double($0) / 1_073_741_824) } ?? "-"
        return "\(udid)  \(memory)  \(slim ?? "-")  \(holder.map { "held by \($0)" } ?? "user")  \(name)"
    }
}

// The phone's Mac Load charts (RemoteLoad.history). Here rather than in RemoteDashboard.swift:
// the iOS app compiles that file but not this one.
extension RemoteLoad {
    /// The samples as one point per finished minute (the minute of the latest sample is still
    /// filling and left out), the last `maxHistory`.
    public static func history(from samples: [LoadSample]) -> [Sample] {
        guard let last = samples.last else { return [] }
        let current = (last.at.timeIntervalSinceReferenceDate / 60).rounded(.down)
        var buckets: [(minute: Double, items: [LoadSample])] = []
        for sample in samples {
            let minute = (sample.at.timeIntervalSinceReferenceDate / 60).rounded(.down)
            guard minute < current else { continue }
            if let index = buckets.indices.last, buckets[index].minute == minute {
                buckets[index].items.append(sample)
            } else {
                buckets.append((minute, [sample]))
            }
        }
        return buckets.suffix(maxHistory).map { bucket in
            let n = Double(bucket.items.count)
            return Sample(at: Date(timeIntervalSinceReferenceDate: bucket.minute * 60),
                          loadPerCore: bucket.items.map(\.loadPerCore).reduce(0, +) / n,
                          memoryPercent: Int((bucket.items.map(\.memoryUsedPercent).reduce(0, +) / n).rounded()),
                          simulators: bucket.items.map(\.simulators).max() ?? 0,
                          builds: bucket.items.map(\.builds).max() ?? 0)
        }
    }
}
