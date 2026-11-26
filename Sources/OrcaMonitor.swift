import Cocoa
import Combine
import Darwin
import Foundation
import os

private let orcaLog = Logger(subsystem: "io.github.xixilys.vibedeck", category: "orca")

struct OrcaAgentItem: Identifiable, Equatable {
    var id: String
    var agentType: String
    var state: String
    var workspace: String
    var repo: String
    var worktreeId: String
    var paneKey: String
    var title: String
    var lastAssistantMessage: String?
    var updatedAt: TimeInterval
    var environment: String? = nil
    var toolName: String? = nil
    var toolInput: String? = nil
    var workingMode: String? = nil
}

enum OrcaPendingKind: String, Equatable {
    case approval
    case inbox
    case unread
    /// Owner-facing alert pushed by a bot (哈吉米 / 小雪) through `~/.local/lib/orca-bot-shared/hud-alerts.json`.
    case botAlert
}

/// Where a bot alert should take the owner when clicked (`target` object of hud-alerts.json v1).
struct BotAlertTarget: Equatable {
    var kind: String?
    var bot: String?
    var chatId: String?
    var itemId: String?
    var worktreeId: String?
    var paneKey: String?
    var terminalHandle: String?
    var environment: String?
    var orcaURL: String?
    var filePath: String?
    var cwd: String?
    var appBundleId: String?
    var conversationId: String?
}

/// Extra fields carried only by `.botAlert` pending items.
struct BotAlertInfo: Equatable {
    var dedupKey: String
    var source: String
    var sourceLabel: String
    var urgent: Bool
    var badge: String
    var createdAt: TimeInterval
    var expiresAt: TimeInterval?
    var stickyPillSec: TimeInterval
    var target: BotAlertTarget
    var kind: String = "info"
    var project: String? = nil
    var options: [String] = []
    var sound: String = "auto"
    var filePath: String? = nil

    /// Whether the menu bar pill should still show the badge text itself (0 = sticky until resolved).
    func isSticky(at now: TimeInterval) -> Bool {
        urgent && (stickyPillSec <= 0 || now < createdAt + stickyPillSec)
    }
}

/// Silent lane status update pushed by `vibe-report status` (`hud-status.json`).
struct AgentStatusItem: Identifiable, Equatable {
    var id: String
    var project: String
    var lane: String
    var state: TaskStatus
    var summary: String
    var progress: String
    var source: String
    var model: String
    var host: TaskHost
    var pid: Int?
    var filePath: String?
    var cwd: String?
    var terminalHandle: String?
    var paneKey: String?
    var worktreeId: String?
    var environment: String?
    var updatedAt: TimeInterval
    var expiresAt: TimeInterval?
    /// False when the report carried no usable `updated_at` and `updatedAt` fell back to the parse time;
    /// such a timestamp must never count as "progress newer than an alert".
    var updatedAtReported: Bool = true
}

/// Plain-Chinese per-project summary pushed by `vibe-report project` (`hud-projects.json`).
struct AgentProjectSummary: Identifiable, Equatable {
    var id: String
    var project: String
    var status: TaskStatus
    var statusKind: String
    var doing: String
    var result: String
    var blocker: String
    var nextStep: String
    var source: String
    var host: TaskHost
    var pid: Int?
    var filePath: String?
    var cwd: String?
    var terminalHandle: String?
    var paneKey: String?
    var worktreeId: String?
    var environment: String?
    var updatedAt: TimeInterval
    var expiresAt: TimeInterval?
    /// False when the report carried no usable `updated_at` and `updatedAt` fell back to the parse time;
    /// such a timestamp must never count as "progress newer than an alert".
    var updatedAtReported: Bool = true
}

struct OrcaPendingItem: Identifiable, Equatable {
    var id: String
    var kind: OrcaPendingKind
    var title: String
    var subtitle: String
    var preview: String
    var worktreeId: String?
    var paneKey: String?
    var orcaSessionId: String?
    var messageId: String?
    var updatedAt: TimeInterval
    var environment: String? = nil
    var botAlert: BotAlertInfo? = nil
    var isUrgent: Bool {
        switch kind {
        case .approval, .inbox: return true
        case .botAlert: return botAlert?.urgent ?? false
        case .unread: return false
        }
    }
    var isUrgentBotAlert: Bool { kind == .botAlert && (botAlert?.urgent ?? false) }
}

enum TaskHost: String, Equatable {
    case mac
    case wsl
    case remote
}

enum TaskSource: String, Equatable {
    case orcaAgent
    case orcaWorker
    case agyRound
    case agyJob
    case swarm
    case wslAgent
    case wslSched
    case agentReport

    var badgeLabel: String {
        switch self {
        case .orcaAgent: return "Orca"
        case .orcaWorker: return "Worker"
        case .agyRound: return "Agy"
        case .agyJob: return "BG"
        case .swarm: return "Swarm"
        case .wslAgent: return "WSL"
        case .wslSched: return "Sched"
        case .agentReport: return L("上报", "Agent")
        }
    }
}

enum TaskStatus: String, Equatable {
    case running
    case waiting
    case blocked
    case failed
    case done
}

struct MonitoredTask: Identifiable, Equatable {
    var id: String
    var host: TaskHost
    var hostLabel: String
    var source: TaskSource
    var status: TaskStatus
    var project: String
    var title: String
    var agentOrModel: String
    var phaseText: String
    var logTail: String
    var startedAt: TimeInterval?
    var lastActivityAt: TimeInterval?
    var pid: Int?
    var rssMB: Double?
    var cwd: String?
    var logPath: String?
    var terminalHandle: String?
    var worktreeId: String?
    var paneKey: String?
    var environment: String?
    var commandPreview: String?

    func isStaleSilent(at now: TimeInterval) -> Bool {
        guard status == .running, let lastActivityAt, now - lastActivityAt >= 180 else { return false }
        return !phaseText.contains("子进程:") && !phaseText.contains("child:")
    }
}

struct CollectorHealth: Identifiable, Equatable {
    var id: String
    var label: String
    var reachable: Bool
    var latencyMs: Int?
    var updatedAt: TimeInterval?
    var activeCount: Int
    var detail: String
    var warning: String?

    func contentEquals(_ other: CollectorHealth) -> Bool {
        id == other.id
            && label == other.label
            && reachable == other.reachable
            && activeCount == other.activeCount
            && detail == other.detail
            && warning == other.warning
    }
}

struct WSLHostSummary: Equatable {
    var host: String
    var reachable: Bool
    var updatedAt: TimeInterval
    var memFreeGB: Double?
    var memTotalGB: Double?
    var rootDiskFreeGB: Double?
    var scratchDiskFreeGB: Double?
    var coresFree: Double?
    var load1m: Double?
    var schedHubAlive: Bool
    var schedStateAgeSec: Int?
    var schedBudgetText: String?
    var warnings: [String]
    var error: String?

    func contentEquals(_ other: WSLHostSummary?) -> Bool {
        guard let other else { return false }
        return host == other.host
            && reachable == other.reachable
            && memFreeGB == other.memFreeGB
            && memTotalGB == other.memTotalGB
            && rootDiskFreeGB == other.rootDiskFreeGB
            && scratchDiskFreeGB == other.scratchDiskFreeGB
            && coresFree == other.coresFree
            && schedHubAlive == other.schedHubAlive
            && schedBudgetText == other.schedBudgetText
            && warnings == other.warnings
            && error == other.error
    }
}

struct OrcaTerminalInfo: Equatable {
    var handle: String
    var worktreeId: String
    var worktreePath: String
    var tabId: String
    var leafId: String
    var paneKey: String
    var title: String
    var preview: String
    var lastOutputAt: TimeInterval?
    var connected: Bool
    var agentIdentity: String?
}

struct AgyScanResult: Equatable {
    var active: [MonitoredTask]
    var recent: [MonitoredTask]
    var health: CollectorHealth
    var matchedTerminalHandles: Set<String>
    var matchedPaneKeys: Set<String>
}

struct OrcaSnapshot: Equatable {
    var reachable: Bool = false
    var updatedAt: TimeInterval = 0
    var running: [OrcaAgentItem] = []
    var pending: [OrcaPendingItem] = []
    var tasks: [MonitoredTask] = []
    var recentTasks: [MonitoredTask] = []
    var collectors: [CollectorHealth] = []
    var wslSummary: WSLHostSummary? = nil
    var agentStatuses: [AgentStatusItem] = []
    var agentProjects: [AgentProjectSummary] = []

    var runningCount: Int { running.count }
    var pendingCount: Int { pending.count }
    var urgentCount: Int { pending.filter(\.isUrgent).count }
    var activeTaskCount: Int { tasks.filter { $0.status == .running }.count }
    var macActiveCount: Int { tasks.filter { $0.status == .running && $0.host == .mac }.count }
    var wslActiveCount: Int { tasks.filter { $0.status == .running && $0.host != .mac }.count }
    var blockedTaskCount: Int {
        tasks.filter { $0.status == .blocked }.count
    }
    var recentFailedCount: Int {
        recentTasks.filter { $0.status == .failed || $0.status == .blocked }.count
    }
    var urgentPending: [OrcaPendingItem] { pending.filter(\.isUrgent) }
    var unreadPending: [OrcaPendingItem] { pending.filter { !$0.isUrgent } }
    /// Unread `priority == urgent` bot alerts, newest first: the 「重要待看」 strip and the pill badge.
    var urgentBotAlerts: [OrcaPendingItem] { pending.filter(\.isUrgentBotAlert) }
    /// Orca approvals / inbox questions (needs a decision inside Orca, not a bot alert).
    var orcaUrgentPending: [OrcaPendingItem] { pending.filter { $0.isUrgent && $0.kind != .botAlert } }
    var anyReachable: Bool { reachable || collectors.contains(where: \.reachable) }

    /// Compare functional state without `updatedAt` timestamp churn so SwiftUI doesn't re-render every idle tick.
    func contentEquals(_ other: OrcaSnapshot) -> Bool {
        guard reachable == other.reachable,
              running == other.running,
              pending == other.pending,
              tasks == other.tasks,
              recentTasks == other.recentTasks,
              agentStatuses == other.agentStatuses,
              agentProjects == other.agentProjects,
              collectors.count == other.collectors.count else { return false }
        for (a, b) in zip(collectors, other.collectors) where !a.contentEquals(b) {
            return false
        }
        switch (wslSummary, other.wslSummary) {
        case (nil, nil): return true
        case (let a?, let b?): return a.contentEquals(b)
        default: return false
        }
    }
}

/// Quiet background monitor for local Orca agents, unread completions, orchestration inbox approvals,
/// agy-rounds / bg.py / multipool_swarm jobs, and remote WSL Orca & process/sched state.
/// Never steals window focus or spawns Orca UI during polling; only activates Orca on explicit user confirmation.
final class OrcaMonitor: ObservableObject {
    static let shared = OrcaMonitor()
    private static let dismissedKey = "vg.orca.dismissedPending"
    private static let snoozedKey = "vg.orca.snoozedPending"
    private static let maxPersistedDismissals = 100

    @Published private(set) var snapshot = OrcaSnapshot()

    private let queue = DispatchQueue(label: "io.github.xixilys.vibedeck.orca-monitor", qos: .utility)
    private let remoteQueue = DispatchQueue(label: "io.github.xixilys.vibedeck.remote-task-monitor", qos: .utility)
    /// 「已读」 ack writes only: never queued behind a 4 s Orca poll, so the ack is on disk within milliseconds.
    private let ackQueue = DispatchQueue(label: "io.github.xixilys.vibedeck.bot-alert-ack", qos: .userInitiated)
    private let stateLock = NSLock()
    private var started = false
    private var polling = false
    private var remotePolling = false
    private var nextPollTimer: DispatchSourceTimer?
    private var nextRemotePollTimer: DispatchSourceTimer?
    private var dismissed: [String: TimeInterval]
    private var snoozedUntil: [String: TimeInterval] = [:]
    private var snoozedSnapshotCache: [String: OrcaPendingItem] = [:]
    private var openWorktreeInFlight = false
    private var lastLoggedSignature = ""

    // Split local / remote caches under `stateLock` so fast local updates never wait on SSH.
    private struct LocalCache {
        var agentData: Data?
        var worktreeData: Data?
        var inboxData: Data?
        var terminals: [OrcaTerminalInfo] = []
        var workerData: Data?
        var agyScan: AgyScanResult?
        var latencyMs: Int?
        var updatedAt: TimeInterval = 0
        var omittedEnvironments: [String] = []
    }

    private struct RemoteCache {
        var hasWSLEnvironment: Bool = true
        var wslAgentData: Data?
        var wslWorktreeData: Data?
        var wslInboxData: Data?
        var wslWorkerData: Data?
        var wslOrcaLatencyMs: Int?
        var wslOrcaUpdatedAt: TimeInterval?
        var wslOrcaError: String?
        var probes: [String: RemoteCollector.RemoteTaskProbe] = [:]
        var probeErrors: [String: String] = [:]
        var probeUpdatedAt: [String: TimeInterval] = [:]
        var lastRemoteAttemptAt: TimeInterval = 0
        var consecutiveFailures: Int = 0
        var cooldownUntil: TimeInterval = 0
    }

    private var localCache = LocalCache()
    private var remoteCache = RemoteCache()

    /// Raw bot alerts (unacked, not filtered by expiry yet: expiry is re-checked on every publish) + file mtimes.
    private var botAlertItems: [OrcaPendingItem] = []
    private var botAlertsMtime: TimeInterval = -1
    private var botAlertsAckMtime: TimeInterval = -1
    /// Bot-alert parse ordering (under `stateLock`): a parse that started earlier never overwrites a newer one.
    private var botAlertsParseSeq: UInt64 = 0
    private var botAlertsAppliedParseSeq: UInt64 = 0
    /// Agent status items (`hud-status.json`) + mtime cache.
    private var agentStatusItems: [AgentStatusItem] = []
    private var agentStatusMtime: TimeInterval = -1
    private var agentStatusParseSeq: UInt64 = 0
    private var agentStatusAppliedParseSeq: UInt64 = 0
    /// Agent project summaries (`hud-projects.json`) + mtime cache.
    private var agentProjectItems: [AgentProjectSummary] = []
    private var agentProjectMtime: TimeInterval = -1
    private var agentProjectParseSeq: UInt64 = 0
    private var agentProjectAppliedParseSeq: UInt64 = 0
    /// Ids acked in this process (under `stateLock`). Filtered out of every publish so an in-flight publish that
    /// read the ack file before our write landed cannot resurrect the item. Alert ids are unique per send.
    private var locallyAckedBotIDs: [String: TimeInterval] = [:]

    /// Monotonic generations (all under `stateLock` except `appliedPublishSeq`, which is main-thread only).
    /// `epoch` bumps on stop(): polls started before it drop their results. `localSeq` / `remoteSeq` order cache
    /// writes. `publishSeq` is taken when a publish copies the caches; the main thread applies only a newer one,
    /// and a dismiss / ack raises the floor so publishes computed before it cannot bring the item back.
    private var epoch: UInt64 = 0
    private var localSeqIssued: UInt64 = 0
    private var localSeqWritten: UInt64 = 0
    private var remoteSeqIssued: UInt64 = 0
    private var remoteSeqWritten: UInt64 = 0
    private var publishSeq: UInt64 = 0
    private var appliedPublishSeq: UInt64 = 0

    private static let runningStates: Set<String> = [
        "working", "running", "thinking", "in_progress", "in-progress"
    ]
    private static let approvalStates: Set<String> = [
        "waiting", "waiting_for_input", "needs_input", "permission", "approval", "blocked", "paused", "error"
    ]

    private init(loadDismissed: Bool = true) {
        let saved = loadDismissed ? (UserDefaults.standard.dictionary(forKey: Self.dismissedKey) ?? [:]) : [:]
        var loaded: [String: TimeInterval] = [:]
        for (k, v) in saved {
            if let num = v as? NSNumber, CFGetTypeID(num) != CFBooleanGetTypeID(), num.doubleValue.isFinite {
                loaded[k] = num.doubleValue
            }
        }
        self.dismissed = loaded
        if loadDismissed, let savedSnooze = UserDefaults.standard.dictionary(forKey: Self.snoozedKey) {
            let now = Date().timeIntervalSince1970
            for (k, v) in savedSnooze {
                if let num = v as? NSNumber, CFGetTypeID(num) != CFBooleanGetTypeID(), num.doubleValue.isFinite, num.doubleValue > now {
                    snoozedUntil[k] = num.doubleValue
                }
            }
        }
    }

    func start() {
        stateLock.lock()
        guard !started else { stateLock.unlock(); return }
        started = true
        stateLock.unlock()
        refreshNow(includeRemote: true)
    }

    func stop() {
        stateLock.lock()
        started = false
        epoch &+= 1
        nextPollTimer?.cancel()
        nextPollTimer = nil
        nextRemotePollTimer?.cancel()
        nextRemotePollTimer = nil
        stateLock.unlock()
    }

    func refreshNow(includeRemote: Bool = true) {
        queue.async { [weak self] in
            self?.pollOnce()
        }
        if includeRemote {
            remoteQueue.async { [weak self] in
                self?.pollRemoteOnce(force: true)
            }
        }
    }

    func refreshRemoteIfStale(minInterval: TimeInterval = 10.0) {
        stateLock.lock()
        let due = (Date().timeIntervalSince1970 - remoteCache.lastRemoteAttemptAt) >= minInterval
        stateLock.unlock()
        if due {
            remoteQueue.async { [weak self] in
                self?.pollRemoteOnce(force: true)
            }
        }
    }

    /// Already-fetched Orca / WSL data for the lane board helper (no extra CLI calls): stdin JSON of vibedeck-mainline.py.
    func boardInputsJSON() -> Data {
        stateLock.lock()
        let lc = localCache
        let rc = remoteCache
        stateLock.unlock()
        func result(_ data: Data?, _ key: String) -> Any {
            guard let data,
                  let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let res = root["result"] as? [String: Any] else { return [] }
            return res[key] ?? []
        }
        func raw(_ data: Data?) -> Any {
            guard let data, let obj = try? JSONSerialization.jsonObject(with: data) else { return [] }
            return obj
        }
        let wslProbe = rc.probes["wsl"]
        let payload: [String: Any] = [
            "mac_worktrees": result(lc.worktreeData, "worktrees"),
            "mac_workers": result(lc.workerData, "workers"),
            "wsl_worktrees": result(rc.wslWorktreeData, "worktrees"),
            "wsl_workers": result(rc.wslWorkerData, "workers"),
            "wsl_lanes": raw(wslProbe?.lanesJSON),
            "sched_runs": raw(wslProbe?.schedRunsJSON),
        ]
        return (try? JSONSerialization.data(withJSONObject: payload)) ?? Data("{}".utf8)
    }

    func dismissPending(_ item: OrcaPendingItem) {
        stateLock.lock()
        snoozedUntil.removeValue(forKey: item.id)
        snoozedSnapshotCache.removeValue(forKey: item.id)
        persistSnoozedLocked()
        stateLock.unlock()
        if item.kind == .botAlert {
            ackBotAlert(item)
            return
        }
        stateLock.lock()
        dismissed[item.id] = max(dismissed[item.id] ?? 0, item.updatedAt)
        persistDismissedLocked()
        let barrier = bumpPublishBarrierLocked()
        stateLock.unlock()
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.appliedPublishSeq = max(self.appliedPublishSeq, barrier)
            var updated = self.snapshot
            updated.pending.removeAll { $0.id == item.id }
            self.snapshot = updated
        }
    }

    func dismissAllUnread() {
        let unread = snapshot.unreadPending
        guard !unread.isEmpty else { return }
        let now = Date().timeIntervalSince1970
        var orcaUnread: [OrcaPendingItem] = []
        var botUnread: [OrcaPendingItem] = []
        for item in unread {
            if item.kind == .botAlert { botUnread.append(item) } else { orcaUnread.append(item) }
        }
        stateLock.lock()
        for item in orcaUnread {
            dismissed[item.id] = max(dismissed[item.id] ?? 0, item.updatedAt)
        }
        for item in botUnread {
            locallyAckedBotIDs[item.id] = now
        }
        if !orcaUnread.isEmpty { persistDismissedLocked() }
        let barrier = bumpPublishBarrierLocked()
        stateLock.unlock()

        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.appliedPublishSeq = max(self.appliedPublishSeq, barrier)
            let ids = Set(unread.map(\.id))
            var updated = self.snapshot
            updated.pending.removeAll { ids.contains($0.id) }
            self.snapshot = updated
        }
        if !botUnread.isEmpty {
            ackBotAlertsBatch(botUnread)
        }
    }

    /// Hide a pending alert for `duration` seconds (default 15 minutes) and reschedule wake-up.
    func snoozePending(_ item: OrcaPendingItem, duration: TimeInterval = 900) {
        let now = Date().timeIntervalSince1970
        let wakeAt = now + max(10, duration)
        stateLock.lock()
        snoozedUntil[item.id] = wakeAt
        snoozedSnapshotCache[item.id] = item
        persistSnoozedLocked()
        let barrier = bumpPublishBarrierLocked()
        stateLock.unlock()
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.appliedPublishSeq = max(self.appliedPublishSeq, barrier)
            var updated = self.snapshot
            updated.pending.removeAll { $0.id == item.id }
            self.snapshot = updated
            NotificationCenter.default.post(name: Self.snoozeScheduleChangedNotification, object: nil)
        }
    }

    static let snoozeScheduleChangedNotification = Notification.Name("io.github.xixilys.vibedeck.snoozeChanged")

    func activeSnoozedIDs(at now: TimeInterval = Date().timeIntervalSince1970) -> Set<String> {
        stateLock.lock()
        defer { stateLock.unlock() }
        return Set(snoozedUntil.filter { $0.value > now }.keys)
    }

    func earliestSnoozeWakeTime() -> TimeInterval? {
        stateLock.lock()
        defer { stateLock.unlock() }
        return snoozedUntil.values.min()
    }

    /// Clears expired snoozes, republishes, and returns the items whose snooze just elapsed.
    func unsnoozeDueNow(now: TimeInterval = Date().timeIntervalSince1970) -> [OrcaPendingItem] {
        var woken: [OrcaPendingItem] = []
        stateLock.lock()
        let dueKeys = snoozedUntil.filter { $0.value <= now }.map(\.key)
        for k in dueKeys {
            snoozedUntil.removeValue(forKey: k)
            if let cached = snoozedSnapshotCache.removeValue(forKey: k) {
                woken.append(cached)
            }
        }
        if !dueKeys.isEmpty { persistSnoozedLocked() }
        stateLock.unlock()
        if !dueKeys.isEmpty {
            publishMergedSnapshotForAlerts()
        }
        return woken
    }

    @discardableResult
    func openFilePath(_ path: String) -> Bool {
        let expanded = (path as NSString).expandingTildeInPath
        guard !expanded.isEmpty, FileManager.default.fileExists(atPath: expanded) else { return false }
        return NSWorkspace.shared.open(URL(fileURLWithPath: expanded))
    }

    func focusAgent(_ agent: OrcaAgentItem) {
        focusWorktree(worktreeId: agent.worktreeId, paneKey: agent.paneKey, terminalHandle: nil, environment: agent.environment)
    }

    func focusItem(_ item: OrcaPendingItem) {
        focusWorktree(worktreeId: item.worktreeId, paneKey: item.paneKey, terminalHandle: nil, environment: item.environment)
    }

    func focusWorktreeId(_ worktreeId: String, environment: String?) {
        focusWorktree(worktreeId: worktreeId, paneKey: nil, environment: environment)
    }

    func focusTask(_ task: MonitoredTask) {
        focusWorktree(
            worktreeId: task.worktreeId,
            paneKey: task.paneKey,
            terminalHandle: task.terminalHandle,
            environment: task.environment
        )
    }

    @discardableResult
    func openTaskLog(_ task: MonitoredTask) -> String? {
        if task.host == .mac {
            let candidate = [task.logPath, task.cwd].compactMap { $0 }.first { !$0.isEmpty && FileManager.default.fileExists(atPath: $0) }
            if let path = candidate {
                NSWorkspace.shared.open(URL(fileURLWithPath: path))
                return nil
            }
            return L("暂无本地日志文件", "No local log file")
        }
        let target = task.hostLabel.lowercased() == "remote" ? "wsl" : task.hostLabel.lowercased()
        let cmd: String
        if let lp = task.logPath, !lp.isEmpty {
            cmd = "ssh \(target) \"tail -n 80 '\(lp)'\""
        } else if let pid = task.pid {
            cmd = "ssh \(target) \"ps -fp \(pid) && ps --ppid \(pid) -o pid,etime,cmd 2>/dev/null || true\""
        } else {
            cmd = "ssh \(target) \"ps -ef | grep -E 'claude|codex|agydisp|sched'\""
        }
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(cmd, forType: .string)
        return L("已复制 WSL 查看命令", "Copied WSL inspect command")
    }

    func quickConfirmInbox(messageId: String, reply: String, environment: String? = nil, completion: @escaping (Bool) -> Void) {
        let body = reply.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !messageId.isEmpty, !body.isEmpty else {
            DispatchQueue.main.async { completion(false) }
            return
        }
        queue.async { [weak self] in
            var args = ["orchestration", "reply", "--id", messageId, "--body", body, "--json"]
            if let env = environment, !env.isEmpty {
                args.insert(contentsOf: ["--environment", env], at: 2)
            }
            let data = Self.runOrca(args, timeout: 8.0)
            let ok: Bool = {
                guard let data,
                      let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return false }
                return (root["ok"] as? Bool) ?? false
            }()
            if ok {
                self?.stateLock.lock()
                self?.dismissed["inbox:\(messageId)"] = Date().timeIntervalSince1970
                self?.persistDismissedLocked()
                self?.stateLock.unlock()
                self?.pollOnce()
                if environment != nil {
                    self?.remoteQueue.async { self?.pollRemoteOnce(force: true) }
                }
            }
            DispatchQueue.main.async { completion(ok) }
        }
    }

    private func persistDismissedLocked() {
        if dismissed.count > Self.maxPersistedDismissals {
            let kept = dismissed.sorted { $0.value > $1.value }.prefix(Self.maxPersistedDismissals)
            dismissed = Dictionary(uniqueKeysWithValues: kept.map { ($0.key, $0.value) })
        }
        UserDefaults.standard.set(dismissed, forKey: Self.dismissedKey)
    }

    private func persistSnoozedLocked() {
        let now = Date().timeIntervalSince1970
        snoozedUntil = snoozedUntil.filter { $0.value > now }
        UserDefaults.standard.set(snoozedUntil, forKey: Self.snoozedKey)
    }

    func focusWorktreeFromAlert(worktreeId: String?, paneKey: String?, terminalHandle: String?, environment: String?) {
        focusWorktree(worktreeId: worktreeId, paneKey: paneKey, terminalHandle: terminalHandle, environment: environment)
    }

    fileprivate func publishMergedSnapshotForAlerts() {
        publishMergedSnapshot(now: Date().timeIntervalSince1970)
    }

    private func focusWorktree(worktreeId: String?, paneKey: String?, terminalHandle: String? = nil, environment: String? = nil) {
        stateLock.lock()
        if openWorktreeInFlight {
            stateLock.unlock()
            return
        }
        openWorktreeInFlight = true
        stateLock.unlock()

        queue.async { [weak self] in
            defer {
                self?.stateLock.lock()
                self?.openWorktreeInFlight = false
                self?.stateLock.unlock()
            }
            let envArgs = (environment?.isEmpty == false) ? ["--environment", environment!] : []
            var switchedTerminal = false

            if let handle = terminalHandle, !handle.isEmpty {
                var args = ["terminal", "switch"] + envArgs + ["--terminal", handle, "--json"]
                if let res = Self.runOrca(args, timeout: 4.0),
                   let root = try? JSONSerialization.jsonObject(with: res) as? [String: Any],
                   (root["ok"] as? Bool) == true {
                    switchedTerminal = true
                }
                args.removeAll()
            }

            let hasWorktree = !(worktreeId ?? "").isEmpty
            let hasPane = !(paneKey ?? "").isEmpty
            if !switchedTerminal && (hasWorktree || hasPane) {
                if let termData = Self.runOrca(["terminal", "list"] + envArgs + ["--json"], timeout: 4.0),
                   let termRoot = try? JSONSerialization.jsonObject(with: termData) as? [String: Any],
                   let res = termRoot["result"] as? [String: Any],
                   let terms = res["terminals"] as? [[String: Any]] {
                    var matchedHandle: String?
                    if let paneKey, !paneKey.isEmpty {
                        matchedHandle = terms.first(where: {
                            let tabId = ($0["tabId"] as? String) ?? ""
                            let leafId = ($0["leafId"] as? String) ?? ""
                            return !tabId.isEmpty && !leafId.isEmpty && "\(tabId):\(leafId)" == paneKey
                        })?["handle"] as? String
                    }
                    if matchedHandle == nil, let worktreeId, !worktreeId.isEmpty {
                        matchedHandle = terms.first(where: { ($0["worktreeId"] as? String) == worktreeId })?["handle"] as? String
                    }
                    if let handle = matchedHandle, !handle.isEmpty {
                        _ = Self.runOrca(["terminal", "switch"] + envArgs + ["--terminal", handle, "--json"], timeout: 4.0)
                        switchedTerminal = true
                    }
                }
                if !switchedTerminal, let worktreeId, !worktreeId.isEmpty, !worktreeId.hasPrefix("folder:") {
                    _ = Self.runOrca(["worktree", "activate"] + envArgs + ["--worktree", "id:\(worktreeId)", "--json"], timeout: 5.0)
                }
            }
            DispatchQueue.main.async {
                let appURL = URL(fileURLWithPath: "/Applications/Orca.app")
                if FileManager.default.fileExists(atPath: appURL.path) {
                    NSWorkspace.shared.openApplication(at: appURL, configuration: NSWorkspace.OpenConfiguration()) { _, _ in }
                }
            }
        }
    }

    private func pollOnce() {
        stateLock.lock()
        guard started else { stateLock.unlock(); return }
        if polling { stateLock.unlock(); return }
        polling = true
        let myEpoch = epoch
        localSeqIssued &+= 1
        let mySeq = localSeqIssued
        stateLock.unlock()

        defer {
            stateLock.lock()
            polling = false
            stateLock.unlock()
        }

        let startNs = DispatchTime.now().uptimeNanoseconds
        var agentData: Data?
        var worktreeData: Data?
        var inboxData: Data?
        var terminalData: Data?
        var workerData: Data?
        let group = DispatchGroup()
        let concurrent = DispatchQueue.global(qos: .utility)

        group.enter()
        concurrent.async {
            agentData = Self.runOrca(["agent", "list", "--json"], timeout: 4.0)
            group.leave()
        }
        group.enter()
        concurrent.async {
            worktreeData = Self.runOrca(["worktree", "ps", "--limit", "200", "--json"], timeout: 4.0)
            group.leave()
        }
        group.enter()
        concurrent.async {
            inboxData = Self.runOrca(["orchestration", "inbox", "--json"], timeout: 4.0)
            group.leave()
        }
        group.enter()
        concurrent.async {
            terminalData = Self.runOrca(["terminal", "list", "--json"], timeout: 4.0)
            group.leave()
        }
        group.enter()
        concurrent.async {
            workerData = Self.runOrca(["orchestration", "worker-list", "--json"], timeout: 4.0)
            group.leave()
        }
        group.wait()

        let now = Date().timeIntervalSince1970
        let latencyMs = Int((DispatchTime.now().uptimeNanoseconds - startNs) / 1_000_000)
        let terminals = Self.parseTerminals(terminalData)
        let agyScan = Self.scanAgyRounds(terminals: terminals, now: now)
        let omittedEnvs = Self.parseOmittedEnvironments(agentData)

        stateLock.lock()
        // Drop results from before a stop() or older than what is already cached.
        guard myEpoch == epoch, mySeq > localSeqWritten else {
            // A stop()+start() while we were fetching swallowed the new start's poll (we held `polling`): re-kick.
            let restart = started
            stateLock.unlock()
            if restart { queue.async { [weak self] in self?.pollOnce() } }
            return
        }
        localSeqWritten = mySeq
        localCache.agentData = agentData
        localCache.worktreeData = worktreeData
        localCache.inboxData = inboxData
        localCache.terminals = terminals
        localCache.workerData = workerData
        localCache.agyScan = agyScan
        localCache.latencyMs = latencyMs
        localCache.updatedAt = now
        localCache.omittedEnvironments = omittedEnvs
        if !omittedEnvs.isEmpty {
            remoteCache.hasWSLEnvironment = omittedEnvs.contains("wsl")
        }
        stateLock.unlock()

        // Published only if still in the same run: a stop() (or stop+start) after the cache write drops it.
        guard let next = publishMergedSnapshot(now: now, epoch: myEpoch) else { return }
        scheduleNextPoll(snapshot: next)
    }

    private func pollRemoteOnce(force: Bool) {
        let now = Date().timeIntervalSince1970
        stateLock.lock()
        guard started else { stateLock.unlock(); return }
        if remotePolling { stateLock.unlock(); return }
        if !force && now < remoteCache.cooldownUntil {
            let delay = max(5.0, remoteCache.cooldownUntil - now)
            stateLock.unlock()
            scheduleNextRemotePoll(interval: delay)
            return
        }
        remotePolling = true
        remoteCache.lastRemoteAttemptAt = now
        let shouldQueryWSLOrca = remoteCache.hasWSLEnvironment
        let myEpoch = epoch
        remoteSeqIssued &+= 1
        let mySeq = remoteSeqIssued
        stateLock.unlock()

        defer {
            stateLock.lock()
            remotePolling = false
            stateLock.unlock()
        }

        RemoteCollector.refreshDiscoveryIfDue()
        let taskHosts = RemoteCollector.taskHosts()

        let group = DispatchGroup()
        let concurrent = DispatchQueue.global(qos: .utility)

        var wslAgentData: Data?
        var wslWorktreeData: Data?
        var wslInboxData: Data?
        var wslWorkerData: Data?
        var wslOrcaLatency: Int?
        let tRemoteStart = DispatchTime.now().uptimeNanoseconds

        if shouldQueryWSLOrca {
            group.enter()
            concurrent.async {
                wslAgentData = Self.runOrca(["agent", "list", "--environment", "wsl", "--json"], timeout: 4.5)
                group.leave()
            }
            group.enter()
            concurrent.async {
                wslWorktreeData = Self.runOrca(["worktree", "ps", "--environment", "wsl", "--limit", "200", "--json"], timeout: 4.5)
                group.leave()
            }
            group.enter()
            concurrent.async {
                wslInboxData = Self.runOrca(["orchestration", "inbox", "--environment", "wsl", "--json"], timeout: 4.5)
                group.leave()
            }
            group.enter()
            concurrent.async {
                wslWorkerData = Self.runOrca(["orchestration", "worker-list", "--environment", "wsl", "--json"], timeout: 4.5)
                group.leave()
            }
        }

        let probeLock = NSLock()
        var newProbes: [String: RemoteCollector.RemoteTaskProbe] = [:]
        var newErrors: [String: String] = [:]

        for host in taskHosts {
            group.enter()
            concurrent.async {
                switch RemoteCollector.pullTasks(host: host, timeout: 8.0) {
                case .success(let probe):
                    probeLock.lock()
                    newProbes[host] = probe
                    probeLock.unlock()
                case .failure(let err):
                    probeLock.lock()
                    newErrors[host] = err.message
                    probeLock.unlock()
                }
                group.leave()
            }
        }

        group.wait()
        let doneAt = Date().timeIntervalSince1970
        let totalRemoteMs = Int((DispatchTime.now().uptimeNanoseconds - tRemoteStart) / 1_000_000)
        if shouldQueryWSLOrca {
            wslOrcaLatency = totalRemoteMs
        }

        let anyRemoteOK = !newProbes.isEmpty || (shouldQueryWSLOrca && wslAgentData != nil)
        stateLock.lock()
        guard myEpoch == epoch, mySeq > remoteSeqWritten else {
            let restart = started
            stateLock.unlock()
            if restart { remoteQueue.async { [weak self] in self?.pollRemoteOnce(force: true) } }
            return
        }
        remoteSeqWritten = mySeq
        if shouldQueryWSLOrca {
            remoteCache.wslAgentData = wslAgentData
            remoteCache.wslWorktreeData = wslWorktreeData
            remoteCache.wslInboxData = wslInboxData
            remoteCache.wslWorkerData = wslWorkerData
            remoteCache.wslOrcaLatencyMs = wslOrcaLatency
            remoteCache.wslOrcaUpdatedAt = doneAt
            remoteCache.wslOrcaError = wslAgentData == nil ? L("WSL Orca 无响应", "WSL Orca offline") : nil
        }
        for (h, p) in newProbes {
            remoteCache.probes[h] = p
            remoteCache.probeErrors.removeValue(forKey: h)
            remoteCache.probeUpdatedAt[h] = doneAt
        }
        for (h, msg) in newErrors {
            remoteCache.probeErrors[h] = msg
            remoteCache.probeUpdatedAt[h] = doneAt
        }
        if anyRemoteOK || taskHosts.isEmpty {
            remoteCache.consecutiveFailures = 0
            remoteCache.cooldownUntil = 0
        } else {
            remoteCache.consecutiveFailures += 1
            let backoff: TimeInterval = remoteCache.consecutiveFailures == 1 ? 30.0 : 60.0
            remoteCache.cooldownUntil = doneAt + backoff
        }
        let failureStreak = remoteCache.consecutiveFailures
        stateLock.unlock()

        guard let next = publishMergedSnapshot(now: doneAt, epoch: myEpoch) else { return }
        let interval: TimeInterval = {
            if !anyRemoteOK && !taskHosts.isEmpty {
                return failureStreak == 1 ? 30.0 : 60.0
            }
            return next.wslActiveCount > 0 ? 15.0 : 25.0
        }()
        scheduleNextRemotePoll(interval: interval)
    }

    /// Identifies one publish: `seq` orders it against other publishes / barriers, `epoch` ties it to one start..stop run.
    struct PublishTicket: Equatable {
        let seq: UInt64
        let epoch: UInt64
    }

    /// Caller holds `stateLock`. nil when the monitor is stopped or `expectedEpoch` (the poll's run) is no longer current.
    private func takePublishTicketLocked(expectedEpoch: UInt64?) -> PublishTicket? {
        guard started, (expectedEpoch ?? epoch) == epoch else { return nil }
        publishSeq &+= 1
        return PublishTicket(seq: publishSeq, epoch: epoch)
    }

    /// Main thread only. The last gate before UI state: re-checks the run under `stateLock` at apply time, so a
    /// publish that was computed before stop() (or before a stop+start) never lands, whatever the queue timing.
    @discardableResult
    private func applyPublished(_ next: OrcaSnapshot, ticket: PublishTicket) -> Bool {
        dispatchPrecondition(condition: .onQueue(.main))
        stateLock.lock()
        let live = started && ticket.epoch == epoch
        stateLock.unlock()
        // A publish from an older run, from older caches, or from before a dismiss / ack is dropped.
        guard live, ticket.seq > appliedPublishSeq else { return false }
        appliedPublishSeq = ticket.seq
        if !snapshot.contentEquals(next) || (snapshot.updatedAt == 0 && next.updatedAt > 0) {
            snapshot = next
        }
        return true
    }

    @discardableResult
    private func publishMergedSnapshot(now: TimeInterval, epoch expectedEpoch: UInt64? = nil) -> OrcaSnapshot? {
        stateLock.lock()
        guard let ticket = takePublishTicketLocked(expectedEpoch: expectedEpoch) else {
            stateLock.unlock()
            return nil
        }
        let lc = localCache
        let rc = remoteCache
        let dismissedCopy = dismissed
        stateLock.unlock()

        let merged = Self.mergeSnapshot(
            localAgentsJSON: lc.agentData,
            localWorktreesJSON: lc.worktreeData,
            localInboxJSON: lc.inboxData,
            localTerminals: lc.terminals,
            localWorkersJSON: lc.workerData,
            macLatencyMs: lc.latencyMs,
            macUpdatedAt: lc.updatedAt,
            agyScan: lc.agyScan,
            wslOrcaAgentsJSON: rc.wslAgentData,
            wslOrcaWorktreesJSON: rc.wslWorktreeData,
            wslOrcaInboxJSON: rc.wslInboxData,
            wslOrcaWorkersJSON: rc.wslWorkerData,
            wslOrcaLatencyMs: rc.wslOrcaLatencyMs,
            wslOrcaUpdatedAt: rc.wslOrcaUpdatedAt,
            wslOrcaError: rc.wslOrcaError,
            hasWSLEnvironment: rc.hasWSLEnvironment,
            remoteProbes: rc.probes,
            remoteErrors: rc.probeErrors,
            remoteUpdatedAt: rc.probeUpdatedAt,
            dismissed: dismissedCopy,
            now: now
        )
        let alerts = currentBotAlerts(now: now)
        let statuses = currentAgentStatuses(now: now)
        let projectSummaries = currentAgentProjects(now: now)
        stateLock.lock()
        let locallyAcked = locallyAckedBotIDs
        let expiredSnoozes = snoozedUntil.filter { $0.value <= now }.map(\.key)
        for k in expiredSnoozes {
            snoozedUntil.removeValue(forKey: k)
            snoozedSnapshotCache.removeValue(forKey: k)
        }
        if !expiredSnoozes.isEmpty { persistSnoozedLocked() }
        let snoozedIDs = Set(snoozedUntil.filter { $0.value > now }.keys)
        stateLock.unlock()
        let next = Self.withBotAlertsAndStatuses(
            merged,
            alerts: alerts.filter { locallyAcked[$0.id] == nil && !snoozedIDs.contains($0.id) },
            statuses: statuses,
            projectSummaries: projectSummaries,
            now: now
        )

        let healthSig = next.collectors.map { "\($0.id):\($0.reachable ? "ok" : "off"):\($0.activeCount)" }.joined(separator: ",")
        let logSig = "mac=\(next.macActiveCount) wsl=\(next.wslActiveCount) pending=\(next.pendingCount) recent=\(next.recentTasks.count) collectors=[\(healthSig)]"
        stateLock.lock()
        let changedLog = (logSig != lastLoggedSignature)
        if changedLog { lastLoggedSignature = logSig }
        stateLock.unlock()
        if changedLog {
            orcaLog.notice("tasks \(logSig, privacy: .public)")
        }

        DispatchQueue.main.async { [weak self] in
            self?.applyPublished(next, ticket: ticket)
        }
        return next
    }

    /// `--selftest`: fixed-order regression for the publish gate on a private instance (no polling, no orca CLI).
    /// Must run on the main thread.
    static func runPublishGateSelfTest() {
        let m = OrcaMonitor(loadDismissed: false)
        var a = OrcaSnapshot(); a.updatedAt = 1
        var b = OrcaSnapshot(); b.updatedAt = 2
        var c = OrcaSnapshot(); c.updatedAt = 3
        m.stateLock.lock(); m.started = true; let run1 = m.epoch; m.stateLock.unlock()
        // 1) poll of run1 wrote its cache and took a ticket; stop() lands before the main-queue apply.
        m.stateLock.lock(); let t1 = m.takePublishTicketLocked(expectedEpoch: run1); m.stateLock.unlock()
        precondition(t1 != nil, "publish gate: live run gets a ticket")
        m.stop()
        precondition(!m.applyPublished(a, ticket: t1!) && m.snapshot.updatedAt == 0, "publish gate: no apply after stop()")
        // 2) quick restart: the run1 ticket still must not land, and a run1 poll can no longer take a ticket.
        m.stateLock.lock(); m.started = true; let run2 = m.epoch; m.stateLock.unlock()
        precondition(run2 != run1)
        precondition(!m.applyPublished(a, ticket: t1!) && m.snapshot.updatedAt == 0, "publish gate: old run dropped after restart")
        m.stateLock.lock(); let stale = m.takePublishTicketLocked(expectedEpoch: run1); m.stateLock.unlock()
        precondition(stale == nil, "publish gate: old-run poll cannot publish after restart")
        // 3) new run publishes in order; an older ticket of the same run arriving late is dropped.
        m.stateLock.lock()
        let t2 = m.takePublishTicketLocked(expectedEpoch: run2)!
        let t3 = m.takePublishTicketLocked(expectedEpoch: nil)!
        m.stateLock.unlock()
        precondition(m.applyPublished(c, ticket: t3) && m.snapshot.updatedAt == 3, "publish gate: current run applies")
        precondition(!m.applyPublished(b, ticket: t2) && m.snapshot.updatedAt == 3, "publish gate: older seq dropped")
        // 4) stopped monitor: alert-only publishes (no expected epoch) get no ticket either.
        m.stop()
        m.stateLock.lock(); let off = m.takePublishTicketLocked(expectedEpoch: nil); m.stateLock.unlock()
        precondition(off == nil, "publish gate: nothing publishes while stopped")
    }

    /// Caller holds `stateLock`. Publishes that copied the caches before this point are stale.
    private func bumpPublishBarrierLocked() -> UInt64 {
        publishSeq &+= 1
        return publishSeq
    }

    private func scheduleNextPoll(snapshot: OrcaSnapshot) {
        stateLock.lock()
        defer { stateLock.unlock() }
        guard started else { return }
        nextPollTimer?.cancel()
        // Each poll spawns five Orca CLI processes (~0.25 s CPU each); poll at full speed only while the board is open.
        let watching = MainlineMonitor.shared.isVisible
        let interval: TimeInterval
        if !snapshot.reachable {
            interval = 30.0
        } else if snapshot.activeTaskCount > 0 || snapshot.pending.contains(where: { $0.kind != .botAlert }) {
            // Bot alerts come from a file + distributed notification, so they never need faster Orca polling.
            interval = watching ? 10.0 : 20.0
        } else {
            interval = watching ? 20.0 : 30.0
        }
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + interval)
        timer.setEventHandler { [weak self] in
            self?.pollOnce()
        }
        nextPollTimer = timer
        timer.resume()
    }

    private func scheduleNextRemotePoll(interval: TimeInterval) {
        stateLock.lock()
        defer { stateLock.unlock() }
        guard started else { return }
        nextRemotePollTimer?.cancel()
        let timer = DispatchSource.makeTimerSource(queue: remoteQueue)
        timer.schedule(deadline: .now() + interval)
        timer.setEventHandler { [weak self] in
            self?.pollRemoteOnce(force: false)
        }
        nextRemotePollTimer = timer
        timer.resume()
    }

    static func resolveBinary() -> String? {
        let candidates = [
            "/usr/local/bin/orca",
            "/Applications/Orca.app/Contents/Resources/bin/orca",
            "/opt/homebrew/bin/orca",
        ]
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    private static func runOrca(_ args: [String], timeout: TimeInterval = 4.0) -> Data? {
        guard let bin = resolveBinary() else { return nil }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: bin)
        process.arguments = args
        let stdout = Pipe()
        process.standardOutput = stdout
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice

        let exited = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in exited.signal() }
        do {
            try process.run()
        } catch {
            return nil
        }

        final class Box { var data = Data() }
        let box = Box()
        let drained = DispatchSemaphore(value: 0)
        DispatchQueue.global(qos: .utility).async {
            box.data = stdout.fileHandleForReading.readDataToEndOfFile()
            drained.signal()
        }

        let deadline = DispatchTime.now() + timeout
        if exited.wait(timeout: deadline) == .timedOut {
            if process.isRunning { kill(process.processIdentifier, SIGKILL) }
            _ = drained.wait(timeout: .now() + 0.3)
            return nil
        }
        _ = drained.wait(timeout: .now() + 1.0)
        guard process.terminationStatus == 0, !box.data.isEmpty else { return nil }
        return box.data
    }

    // MARK: - Pure Snapshot Parser

    private static func normalizeEpoch(_ raw: Any?) -> TimeInterval? {
        guard let num = raw as? NSNumber, CFGetTypeID(num) != CFBooleanGetTypeID() else { return nil }
        let val = num.doubleValue
        guard val.isFinite, val > 0 else { return nil }
        return val > 10_000_000_000 ? val / 1000.0 : val
    }

    private static let markdownLinkRegex = try? NSRegularExpression(pattern: #"\[([^\]]+)\]\([^)]+\)"#)
    private static let jobStemSuffixRegex = try? NSRegularExpression(pattern: #"(?i)(?:-\d{4}(?:\d{4})?|-(?:r|v|retry|fix)\d*|-(?:codex|claude|opus|sonnet)|-(?:run|resume|rerun|l4|a100|h100|g4|t4|gpu|cpu))+$"#)

    static func compactText(_ raw: String?, limit: Int = 140) -> String {
        guard let raw else { return "" }
        var cleaned = raw
        if let regex = markdownLinkRegex {
            let range = NSRange(cleaned.startIndex..<cleaned.endIndex, in: cleaned)
            cleaned = regex.stringByReplacingMatches(in: cleaned, options: [], range: range, withTemplate: "$1")
        }
        cleaned = cleaned
            .replacingOccurrences(of: "**", with: "")
            .replacingOccurrences(of: "`", with: "")
        let collapsed = cleaned
            .replacingOccurrences(of: "\r", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
        guard collapsed.count > limit else { return collapsed }
        return String(collapsed.prefix(limit)) + "…"
    }

    static func jobStem(_ tag: String) -> String {
        guard let regex = jobStemSuffixRegex else { return tag }
        let range = NSRange(tag.startIndex..<tag.endIndex, in: tag)
        let stripped = regex.stringByReplacingMatches(in: tag, options: [], range: range, withTemplate: "")
        return stripped.isEmpty ? tag : stripped
    }

    private static func stripProjectPrefix(_ raw: String) -> String {
        ProjectRegistry.parseSplitLabel(raw).preferred
    }

    private static func compactProjectToken(_ raw: String) -> String {
        ProjectRegistry.compactToken(raw)
    }

    private static func canonicalProjectInfo(_ raw: String, repo: String? = nil, hint: String? = nil, cwd: String? = nil, title: String? = nil) -> (key: String, name: String) {
        ProjectRegistry.shared.resolve(raw, repo: repo, hint: hint, cwd: cwd, title: title, stripPrefix: stripProjectPrefix)
    }

    static func canonicalProjectKey(_ raw: String, repo: String? = nil, hint: String? = nil, cwd: String? = nil, title: String? = nil) -> String {
        canonicalProjectInfo(raw, repo: repo, hint: hint, cwd: cwd, title: title).key
    }

    static func canonicalProjectName(_ raw: String, repo: String? = nil, hint: String? = nil, cwd: String? = nil, title: String? = nil) -> String {
        canonicalProjectInfo(raw, repo: repo, hint: hint, cwd: cwd, title: title).name
    }

    static func isResidentBotProject(_ raw: String) -> Bool {
        ProjectRegistry.shared.isResidentBot(raw, stripPrefix: stripProjectPrefix)
    }

    static func isResidentBotTask(_ task: MonitoredTask) -> Bool {
        let raw = task.project.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { return false }
        if isResidentBotProject(raw) { return true }
        let cname = canonicalProjectName(raw)
        return !cname.isEmpty && isResidentBotProject(cname)
    }

    private static let trailingDurationRegex = try? NSRegularExpression(pattern: #"\s*\(\s*((?:\d+\s*[hms])+(?:\s*\d+\s*[hms])*|刚刚)\s*\)\s*$"#)

    static func friendlySubprocessPhase(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return L("后台任务运行中", "Background task running") }
        var body = trimmed
        var duration = ""
        if let regex = trailingDurationRegex,
           let match = regex.firstMatch(in: trimmed, range: NSRange(trimmed.startIndex..<trimmed.endIndex, in: trimmed)),
           let durRange = Range(match.range(at: 1), in: trimmed),
           let fullRange = Range(match.range(at: 0), in: trimmed) {
            duration = " (" + String(trimmed[durRange]).trimmingCharacters(in: .whitespacesAndNewlines) + ")"
            body = String(trimmed[..<fullRange.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let low = body.lowercased()
        let summary: String
        if low.contains("pytest") || low.contains("unittest") || low.contains("vitest")
            || low.contains("jest") || low.contains("cargo test") || low.contains("go test") {
            summary = L("正在运行自动化测试", "Running automated tests")
        } else if low.contains("verilator") || low.contains("swiftc") || low.contains("build.sh")
            || low.contains("cmake") || low.contains("ninja") || low.contains("cargo build")
            || low.hasPrefix("make ") || low == "make" || low.contains("gcc") || low.contains("clang") {
            summary = L("正在编译构建", "Compiling and building")
        } else if low.hasPrefix("git ") || low.contains("/git ") {
            summary = L("正在执行代码版本操作", "Running git operation")
        } else if low.contains("codex") || low.contains("claude") || low.contains("dsh")
            || low.contains("agy") || low.contains("opencode") {
            summary = L("后台代理子进程运行中", "Agent subprocess running")
        } else if low.contains("python") || low.hasPrefix("uv ") || low.contains("/uv ")
            || low.contains("node") || low.contains("ruby") || low.hasPrefix("bash ")
            || low.hasPrefix("sh ") || low.hasPrefix("zsh ") {
            summary = L("正在运行后台脚本", "Running background script")
        } else {
            summary = L("后台任务运行中", "Background task running")
        }
        return summary + duration
    }

    static func isRawUserQuestion(_ raw: String) -> Bool {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return false }
        if s.hasPrefix("正在") { return false }
        if s.hasPrefix(">") || s.hasPrefix("❯") || s.hasPrefix("➜") { return true }
        if s.contains("？") || s.contains("?") { return true }
        for marker in ["为什么", "吗", "呀", "喵", "没有", "意义是什么", "怎么回事", "不用管"] {
            if s.contains(marker) { return true }
        }
        for prefix in ["你", "我", "帮我", "这个是", "那这个", "请帮我"] {
            if s.hasPrefix(prefix) { return true }
        }
        return false
    }

    static func agentPhaseText(
        lastMessage: String?,
        toolName: String? = nil,
        toolInput: String? = nil,
        workingMode: String? = nil,
        termPreview: String? = nil,
        termTitle: String?,
        agentTitle: String?,
        projectName: String
    ) -> String {
        if workingMode?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "monitoring" {
            return L("正在盯后台任务，等待阶段结果", "Monitoring background tasks")
        }
        if let rawTool = toolName?.trimmingCharacters(in: .whitespacesAndNewlines), !rawTool.isEmpty {
            let tool = rawTool.lowercased()
            let input = (toolInput ?? "").lowercased()
            switch tool {
            case "run_command", "bash", "shell", "exec_command":
                if input.contains("pytest") || input.contains("--selftest") {
                    return L("正在运行测试核验", "Running verification tests")
                }
                if input.contains("build.sh") || input.contains("swiftc") {
                    return L("正在编译构建", "Building project")
                }
                return L("正在执行命令与状态检查", "Running shell commands")
            case "edit_file", "write_file", "edit", "write", "replace_file_content", "multi_replace_file_content":
                return L("正在修改代码与配置", "Editing code and config")
            case "read_file", "read", "grep", "glob", "list_dir", "find_by_name", "grep_search":
                return L("正在查阅代码与日志", "Reading code and logs")
            case "invoke_subagent", "agent", "run_workflow", "swarm":
                return L("正在调度子代理并行推进", "Coordinating subagents")
            case "search_web", "websearch", "read_url_content":
                return L("正在检索外部资料", "Searching web references")
            default:
                return L("正在调用工具处理任务", "Running tool action")
            }
        }
        let msg = compactText(lastMessage, limit: 120)
        if !msg.isEmpty && !isRawUserQuestion(msg) { return msg }

        if let preview = termPreview, !preview.isEmpty {
            let lines = preview
                .replacingOccurrences(of: "\r", with: "\n")
                .split(separator: "\n", omittingEmptySubsequences: true)
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            for line in lines.reversed() {
                if line.count < 6 { continue }
                if line.hasPrefix(">") || line.hasPrefix("#") || line.hasPrefix("$") { continue }
                if ["➜", "❯", "┃", "─", "━", "▸", "$(", "http://", "https://", "```"].contains(where: { line.contains($0) }) { continue }
                if ["/Users/", "/Volumes/", "/home/", "/mnt/"].contains(where: { line.contains($0) }) { continue }
                let cleanedLine = line.hasPrefix("• ") ? String(line.dropFirst(2)) : (line.hasPrefix("- ") ? String(line.dropFirst(2)) : line)
                let clean = compactText(cleanedLine, limit: 80)
                if clean.count >= 6, !isRawUserQuestion(clean) {
                    return clean
                }
            }
        }

        let shells: Set<String> = ["zsh", "-zsh", "bash", "-bash", "sh", "-sh", "fish", "login", "tmux", "agy", "claude", "codex"]
        if let t = termTitle {
            let clean = compactText(t, limit: 120)
            let low = clean.lowercased()
            let isGenericTerminal = low == "terminal" || low.hasPrefix("terminal ") || low.hasPrefix("..")
            if !clean.isEmpty, !shells.contains(low), !isGenericTerminal, clean != projectName, !isRawUserQuestion(clean) {
                return clean
            }
        }
        if let a = agentTitle {
            let clean = compactText(a, limit: 120)
            let low = clean.lowercased()
            if !clean.isEmpty, !shells.contains(low), clean != projectName, canonicalProjectName(clean) != projectName, !isRawUserQuestion(clean) {
                return clean
            }
        }
        return L("正在推进当前会话任务", "Working on active session")
    }

    static func parseSnapshot(
        agentListJSON: Data?,
        worktreePSJSON: Data?,
        inboxJSON: Data?,
        dismissed: [String: TimeInterval],
        now: TimeInterval
    ) -> OrcaSnapshot {
        var snapshot = OrcaSnapshot(reachable: false, updatedAt: now, running: [], pending: [])

        func decodeResult(_ data: Data?) -> [String: Any]? {
            guard let data,
                  let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  (root["ok"] as? Bool) == true,
                  let res = root["result"] as? [String: Any] else { return nil }
            return res
        }

        var agents: [OrcaAgentItem] = []

        let wtResult = decodeResult(worktreePSJSON)
        let rawWorktrees = (wtResult?["worktrees"] as? [[String: Any]]) ?? []
        struct WTAgentMeta {
            var mainState: String?
            var hasRunningChild: Bool
            var activityStatus: String?
            var title: String?
            var prompt: String?
            var toolName: String?
            var toolInput: String?
            var workingMode: String?
            var lastMessage: String?
        }
        var wtMetaByKey: [String: WTAgentMeta] = [:]
        for wt in rawWorktrees {
            for wa in (wt["agents"] as? [[String: Any]]) ?? [] {
                let ms = ((wa["mainAgent"] as? [String: Any])?["state"] as? String)?.lowercased()
                let children = (wa["children"] as? [[String: Any]]) ?? []
                let hasChild = children.contains { child in
                    runningStates.contains(((child["state"] as? String) ?? "").lowercased())
                }
                let actStatus = ((wa["activity"] as? [String: Any])?["status"] as? String)?.lowercased()
                let meta = WTAgentMeta(
                    mainState: ms,
                    hasRunningChild: hasChild,
                    activityStatus: actStatus,
                    title: wa["taskTitle"] as? String,
                    prompt: wa["prompt"] as? String,
                    toolName: wa["toolName"] as? String,
                    toolInput: wa["toolInput"] as? String,
                    workingMode: wa["workingMode"] as? String,
                    lastMessage: wa["lastAssistantMessage"] as? String
                )
                if let pk = wa["paneKey"] as? String, !pk.isEmpty { wtMetaByKey[pk] = meta }
                if let sid = wa["orcaSessionId"] as? String, !sid.isEmpty { wtMetaByKey[sid] = meta }
            }
        }
        let settledMainStates: Set<String> = [
            "done", "idle", "completed", "stopped", "exited", "succeeded", "abandoned", "cancelled", "error", "failed"
        ]

        if let agentResult = decodeResult(agentListJSON),
           let rawAgents = agentResult["agents"] as? [[String: Any]] {
            snapshot.reachable = true
            for row in rawAgents {
                let rawSessionId = (row["orcaSessionId"] as? String) ?? ""
                let paneKey = (row["paneKey"] as? String) ?? ""
                let sessionId = rawSessionId.isEmpty ? paneKey : rawSessionId
                guard !sessionId.isEmpty else { continue }
                let state = ((row["state"] as? String) ?? "").lowercased()
                let agentType = (row["agent"] as? String) ?? (row["agentType"] as? String) ?? "agent"
                let workspace = (row["workspace"] as? String) ?? ""
                let repo = (row["repo"] as? String) ?? ""
                let worktreeId = (row["worktreeId"] as? String) ?? ""
                let meta = (!paneKey.isEmpty ? wtMetaByKey[paneKey] : nil) ?? (!rawSessionId.isEmpty ? wtMetaByKey[rawSessionId] : nil)
                let rawTitle = (row["title"] as? String) ?? (row["conversationName"] as? String) ?? workspace
                let wtTitle = meta?.title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let wtPrompt = meta?.prompt?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let title = !wtTitle.isEmpty ? wtTitle : ((!wtPrompt.isEmpty && (rawTitle.isEmpty || rawTitle == workspace)) ? wtPrompt : rawTitle)
                let lastMsg = (row["lastAssistantMessage"] as? String) ?? meta?.lastMessage
                let updatedAt = normalizeEpoch(row["updatedAt"]) ?? now

                let item = OrcaAgentItem(
                    id: sessionId,
                    agentType: agentType,
                    state: state,
                    workspace: workspace.isEmpty ? repo : workspace,
                    repo: repo,
                    worktreeId: worktreeId,
                    paneKey: paneKey,
                    title: title,
                    lastAssistantMessage: lastMsg,
                    updatedAt: updatedAt,
                    toolName: meta?.toolName,
                    toolInput: meta?.toolInput,
                    workingMode: meta?.workingMode
                )
                agents.append(item)
                if runningStates.contains(state) {
                    let isSettledWrapper: Bool = {
                        guard let meta, let ms = meta.mainState, settledMainStates.contains(ms), !meta.hasRunningChild else {
                            return false
                        }
                        if let act = meta.activityStatus, runningStates.contains(act) { return false }
                        return true
                    }()
                    if !isSettledWrapper {
                        snapshot.running.append(item)
                    }
                }
            }
        }

        var pending: [OrcaPendingItem] = []
        var seenSessionPending = Set<String>()

        // 1) Agents directly waiting on approval / input
        for agent in agents where approvalStates.contains(agent.state) {
            let pid = "agent:\(agent.id)"
            if let dismissedAt = dismissed[pid], dismissedAt >= agent.updatedAt { continue }
            seenSessionPending.insert(agent.id)
            let subtitle = [agent.agentType, agent.workspace].filter { !$0.isEmpty }.joined(separator: " · ")
            let preview = compactText(agent.lastAssistantMessage)
            pending.append(OrcaPendingItem(
                id: pid,
                kind: .approval,
                title: agent.title.isEmpty ? agent.workspace : agent.title,
                subtitle: subtitle,
                preview: preview.isEmpty ? L("等待确认或输入", "Waiting for approval or input") : preview,
                worktreeId: agent.worktreeId.isEmpty ? nil : agent.worktreeId,
                paneKey: agent.paneKey.isEmpty ? nil : agent.paneKey,
                orcaSessionId: agent.id,
                messageId: nil,
                updatedAt: agent.updatedAt
            ))
        }

        // 2) Unhandled orchestration inbox questions / asks / handoffs
        if let inboxResult = decodeResult(inboxJSON),
           let messages = inboxResult["messages"] as? [[String: Any]] {
            snapshot.reachable = true
            let actionableTypes: Set<String> = ["question", "ask", "handoff", "approval"]
            for (index, msg) in messages.enumerated() {
                guard let msgId = msg["id"] as? String, !msgId.isEmpty else { continue }
                let handled = (msg["handled"] as? Bool) ?? false
                guard !handled else { continue }
                let msgType = ((msg["type"] as? String) ?? "").lowercased()
                guard actionableTypes.contains(msgType) else { continue }
                let to = ((msg["to"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                let subjectRaw = (msg["subject"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                if subjectRaw.hasPrefix("[QQ]") { continue }
                if msgType == "handoff" && (to.hasPrefix("run:") || to.hasPrefix("term_") || to.hasPrefix("orca_session_id:")) { continue }
                if to.hasPrefix("term_") { continue }

                let pid = "inbox:\(msgId)"
                let msgAt = normalizeEpoch(msg["updatedAt"]) ?? normalizeEpoch(msg["createdAt"]) ?? (now - Double(index) * 0.001)
                if let dismissedAt = dismissed[pid], dismissedAt >= msgAt { continue }

                let from = (msg["from"] as? String) ?? ""
                let matchedAgent = agents.first {
                    $0.id == from || ("orca_session_id:" + $0.id) == from || $0.paneKey == from
                }
                let subject = subjectRaw
                let body = compactText(msg["body"] as? String)
                let subtitle = matchedAgent.map { "\($0.agentType) · \($0.workspace)" } ?? (from.isEmpty ? msgType : from)

                pending.append(OrcaPendingItem(
                    id: pid,
                    kind: .inbox,
                    title: subject.isEmpty ? L("待确认消息", "Pending confirmation") : subject,
                    subtitle: subtitle,
                    preview: body,
                    worktreeId: matchedAgent?.worktreeId,
                    paneKey: matchedAgent.flatMap { $0.paneKey.isEmpty ? nil : $0.paneKey },
                    orcaSessionId: matchedAgent?.id,
                    messageId: msgId,
                    updatedAt: msgAt
                ))
            }
        }

        // 3) Active / non-archived worktrees marked unread that have at least one agent
        if !rawWorktrees.isEmpty {
            snapshot.reachable = true
            for wt in rawWorktrees {
                let isArchived = (wt["isArchived"] as? Bool) ?? false
                let unread = (wt["unread"] as? Bool) ?? false
                guard !isArchived, unread else { continue }
                let wtAgents = wt["agents"] as? [[String: Any]] ?? []
                guard !wtAgents.isEmpty else { continue }
                // An agent is still working here: it is already counted as running, not as an unread result.
                if wtAgents.contains(where: { runningStates.contains((($0["state"] as? String) ?? "").lowercased()) }) { continue }

                let worktreeId = (wt["worktreeId"] as? String) ?? ""
                let displayName = (wt["displayName"] as? String) ?? ""
                let repo = (wt["repo"] as? String) ?? ""
                let wtPreview = compactText(wt["preview"] as? String)
                let wtAt = normalizeEpoch(wt["lastActivityAt"]) ?? normalizeEpoch(wt["lastOutputAt"]) ?? now

                // Pick most recently updated non-working agent in this worktree
                let matchingAgents = agents
                    .filter { $0.worktreeId == worktreeId && !runningStates.contains($0.state) }
                    .sorted { $0.updatedAt > $1.updatedAt }
                if let best = matchingAgents.first {
                    if seenSessionPending.contains(best.id) { continue }
                    let pid = "unread:\(worktreeId)"
                    let ts = max(best.updatedAt, wtAt)
                    if let dismissedAt = dismissed[pid], dismissedAt >= ts { continue }
                    let preview = compactText(best.lastAssistantMessage)
                    pending.append(OrcaPendingItem(
                        id: pid,
                        kind: .unread,
                        title: displayName.isEmpty ? best.title : displayName,
                        subtitle: [best.agentType, repo].filter { !$0.isEmpty }.joined(separator: " · "),
                        preview: preview.isEmpty ? (wtPreview.isEmpty ? L("有未读完成结果待查看", "Unread agent update") : wtPreview) : preview,
                        worktreeId: worktreeId.isEmpty ? nil : worktreeId,
                        paneKey: best.paneKey.isEmpty ? nil : best.paneKey,
                        orcaSessionId: best.id,
                        messageId: nil,
                        updatedAt: ts
                    ))
                } else {
                    // Fallback to worktree's own non-working agent entry
                    let nonWorking = wtAgents.first { !runningStates.contains((($0["state"] as? String) ?? "").lowercased()) }
                    guard let agentRow = nonWorking else { continue }
                    let rowPane = agentRow["paneKey"] as? String
                    let sid = (agentRow["orcaSessionId"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? rowPane
                    if let sid, seenSessionPending.contains(sid) { continue }
                    let pid = "unread:\(worktreeId)"
                    if let dismissedAt = dismissed[pid], dismissedAt >= wtAt { continue }
                    let agentType = (agentRow["agentType"] as? String) ?? "agent"
                    let conv = (agentRow["conversationName"] as? String) ?? ""
                    let msg = compactText(agentRow["lastAssistantMessage"] as? String)
                    pending.append(OrcaPendingItem(
                        id: pid,
                        kind: .unread,
                        title: displayName.isEmpty ? conv : displayName,
                        subtitle: [agentType, repo].filter { !$0.isEmpty }.joined(separator: " · "),
                        preview: msg.isEmpty ? wtPreview : msg,
                        worktreeId: worktreeId.isEmpty ? nil : worktreeId,
                        paneKey: (rowPane?.isEmpty == false) ? rowPane : nil,
                        orcaSessionId: sid,
                        messageId: nil,
                        updatedAt: wtAt
                    ))
                }
            }
        }

        let rank: (OrcaPendingKind) -> Int = {
            switch $0 {
            case .approval: return 0
            case .inbox: return 1
            case .unread, .botAlert: return 2
            }
        }
        snapshot.running.sort { $0.updatedAt > $1.updatedAt }
        snapshot.pending = pending.sorted { a, b in
            let ra = rank(a.kind), rb = rank(b.kind)
            if ra != rb { return ra < rb }
            return a.updatedAt > b.updatedAt
        }
        return snapshot
    }

    // MARK: - Extended Multi-Source Parsers & Merger

    private static let isoFormatterNoFrac: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()

    private static let isoFormatterFrac: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()

    static func parseISOTime(_ raw: String?) -> TimeInterval? {
        guard let raw else { return nil }
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return nil }
        return isoFormatterFrac.date(from: s)?.timeIntervalSince1970
            ?? isoFormatterNoFrac.date(from: s)?.timeIntervalSince1970
    }

    private static func readFileTailLines(atPath path: String, maxLines: Int = 6, maxBytes: Int = 8192, maxChars: Int = 520) -> (tail: String, mtime: TimeInterval?) {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: path) else { return ("", nil) }
        let mtime = (attrs[.modificationDate] as? Date)?.timeIntervalSince1970
        let size = (attrs[.size] as? NSNumber)?.uint64Value ?? 0
        guard size > 0, let fh = FileHandle(forReadingAtPath: path) else { return ("", mtime) }
        defer { try? fh.close() }
        let offset = size > UInt64(maxBytes) ? size - UInt64(maxBytes) : 0
        try? fh.seek(toOffset: offset)
        let data = fh.readDataToEndOfFile()
        let raw = String(decoding: data, as: UTF8.self)
        let lines = raw
            .replacingOccurrences(of: "\r", with: "\n")
            .split(separator: "\n", omittingEmptySubsequences: true)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard !lines.isEmpty else { return ("", mtime) }
        let joined = lines.suffix(maxLines).joined(separator: "\n")
        if joined.count > maxChars {
            return ("…" + String(joined.suffix(maxChars - 1)), mtime)
        }
        return (joined, mtime)
    }

    static func parseOmittedEnvironments(_ agentListJSON: Data?) -> [String] {
        guard let data = agentListJSON,
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              (root["ok"] as? Bool) == true,
              let res = root["result"] as? [String: Any],
              let scope = res["hostScope"] as? [String: Any],
              let omitted = scope["omittedHostSelectors"] as? [[String: Any]] else { return [] }
        var envs: [String] = []
        for entry in omitted {
            let sel = (entry["selector"] as? String) ?? ""
            if let range = sel.range(of: "--environment ") {
                let name = String(sel[range.upperBound...]).trimmingCharacters(in: .whitespaces)
                if !name.isEmpty && !envs.contains(name) {
                    envs.append(name)
                }
            }
        }
        // Only auto-probe `wsl` if present to avoid touching disconnected remote boxes.
        return envs.filter { $0 == "wsl" }
    }

    static func parseTerminals(_ data: Data?) -> [OrcaTerminalInfo] {
        guard let data,
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              (root["ok"] as? Bool) == true,
              let res = root["result"] as? [String: Any],
              let rows = res["terminals"] as? [[String: Any]] else { return [] }
        return rows.compactMap { row in
            guard let handle = row["handle"] as? String, !handle.isEmpty else { return nil }
            let tabId = (row["tabId"] as? String) ?? ""
            let leafId = (row["leafId"] as? String) ?? ""
            let paneKey = (!tabId.isEmpty && !leafId.isEmpty) ? "\(tabId):\(leafId)" : ""
            return OrcaTerminalInfo(
                handle: handle,
                worktreeId: (row["worktreeId"] as? String) ?? "",
                worktreePath: (row["worktreePath"] as? String) ?? "",
                tabId: tabId,
                leafId: leafId,
                paneKey: paneKey,
                title: (row["title"] as? String) ?? "",
                preview: (row["preview"] as? String) ?? "",
                lastOutputAt: normalizeEpoch(row["lastOutputAt"]),
                connected: (row["connected"] as? Bool) ?? false,
                agentIdentity: row["agentIdentity"] as? String
            )
        }
    }

    static func parseWorktreeMeta(_ data: Data?) -> [String: (displayName: String, repo: String)] {
        guard let data,
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              (root["ok"] as? Bool) == true,
              let res = root["result"] as? [String: Any],
              let worktrees = res["worktrees"] as? [[String: Any]] else { return [:] }
        var out: [String: (displayName: String, repo: String)] = [:]
        for wt in worktrees {
            guard let wid = wt["worktreeId"] as? String, !wid.isEmpty else { continue }
            let disp = (wt["displayName"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let repo = (wt["repo"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            out[wid] = (disp, repo)
            if let pathPart = wid.components(separatedBy: "::").last, !pathPart.isEmpty, out[pathPart] == nil {
                out[pathPart] = (disp, repo)
            }
        }
        return out
    }

    static func parseWorkers(
        _ data: Data?,
        host: TaskHost,
        hostLabel: String,
        environment: String?,
        terminalsByHandle: [String: OrcaTerminalInfo] = [:],
        worktreeMetaById: [String: (displayName: String, repo: String)] = [:],
        now: TimeInterval
    ) -> (active: [MonitoredTask], recent: [MonitoredTask]) {
        guard let data,
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              (root["ok"] as? Bool) == true,
              let res = root["result"] as? [String: Any],
              let workers = res["workers"] as? [[String: Any]] else { return ([], []) }

        var active: [MonitoredTask] = []
        var recent: [MonitoredTask] = []
        let settledStates: Set<String> = ["succeeded", "failed", "abandoned", "stopped", "cancelled", "done", "completed", "timed_out"]
        let activeStates: Set<String> = ["ready", "running", "starting", "dispatched", "working", "alive", "in_progress", "blocked", "waiting"]
        let liveLiveness: Set<String> = ["live", "running", "alive", "starting"]
        let deadLiveness: Set<String> = ["exited", "dead", "stopped", "terminated"]
        let deadTerminalStates: Set<String> = ["released", "closed", "exited"]

        func dedupPhase(_ rawTokens: [String]) -> String {
            var seen = Set<String>()
            var out: [String] = []
            for tok in rawTokens {
                let t = tok.trimmingCharacters(in: .whitespacesAndNewlines)
                if !t.isEmpty && seen.insert(t.lowercased()).inserted {
                    out.append(t)
                }
            }
            return out.joined(separator: " · ")
        }

        for w in workers {
            let dispatchId = (w["dispatchId"] as? String) ?? ""
            guard !dispatchId.isEmpty else { continue }
            let state = ((w["state"] as? String) ?? "").lowercased()
            let outcome = ((w["outcome"] as? String) ?? "").lowercased()
            let liveness = ((w["liveness"] as? String) ?? "").lowercased()
            let terminalState = ((w["terminalState"] as? String) ?? "").lowercased()
            let attention = (w["attention"] as? [String]) ?? []
            let agentLabel = (w["agent"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "Worker"
            let workspaceRaw = (w["workspace"] as? String) ?? ""
            let wsPath = workspaceRaw.components(separatedBy: "::").last ?? workspaceRaw
            let wtMeta = worktreeMetaById[workspaceRaw] ?? worktreeMetaById[wsPath]
            let repoHint = (wtMeta?.repo.isEmpty == false ? wtMeta?.repo : nil) ?? ProjectRegistry.repoFromWorkspacePath(wsPath)
            let rawName = (wtMeta?.displayName.isEmpty == false ? wtMeta?.displayName : nil)
                ?? repoHint
                ?? (URL(fileURLWithPath: wsPath).lastPathComponent.isEmpty ? workspaceRaw : URL(fileURLWithPath: wsPath).lastPathComponent)
            let taskId = (w["taskId"] as? String) ?? dispatchId
            let project = Self.canonicalProjectName(rawName, repo: repoHint, hint: wsPath, cwd: wsPath, title: taskId)
            let termHandle = w["terminal"] as? String
            let term = termHandle.flatMap { terminalsByHandle[$0] }
            let startedAt = normalizeEpoch(w["startedAt"]) ?? normalizeEpoch(w["createdAt"])
            let updatedAt = normalizeEpoch(w["updatedAt"]) ?? startedAt

            let isLive = !settledStates.contains(state)
                && !settledStates.contains(outcome)
                && !deadLiveness.contains(liveness)
                && !deadTerminalStates.contains(terminalState)
                && (liveLiveness.contains(liveness) || activeStates.contains(state) || outcome == "in_progress")

            if isLive {
                let status: TaskStatus = (liveness == "unverifiable" || state == "blocked" || attention.contains("failure")) ? .blocked : .running
                let phase = dedupPhase([state, outcome, liveness] + attention)
                let tailLines = (term?.preview ?? "")
                    .split(separator: "\n", omittingEmptySubsequences: true)
                    .suffix(5)
                    .joined(separator: "\n")
                active.append(MonitoredTask(
                    id: "worker:\(host.rawValue):\(dispatchId)",
                    host: host,
                    hostLabel: hostLabel,
                    source: .orcaWorker,
                    status: status,
                    project: project,
                    title: taskId,
                    agentOrModel: agentLabel,
                    phaseText: phase,
                    logTail: tailLines,
                    startedAt: startedAt,
                    lastActivityAt: term?.lastOutputAt ?? updatedAt,
                    pid: nil,
                    rssMB: nil,
                    cwd: wsPath.isEmpty ? nil : wsPath,
                    logPath: nil,
                    terminalHandle: termHandle,
                    worktreeId: workspaceRaw.isEmpty ? nil : workspaceRaw,
                    paneKey: term?.paneKey.isEmpty == false ? term?.paneKey : nil,
                    environment: environment,
                    commandPreview: nil
                ))
            } else if let ts = updatedAt, now - ts <= 1800, (state == "failed" || state == "abandoned") {
                recent.append(MonitoredTask(
                    id: "worker-rec:\(host.rawValue):\(dispatchId)",
                    host: host,
                    hostLabel: hostLabel,
                    source: .orcaWorker,
                    status: state == "abandoned" ? .blocked : .failed,
                    project: project,
                    title: taskId,
                    agentOrModel: agentLabel,
                    phaseText: dedupPhase([state, liveness] + attention),
                    logTail: "",
                    startedAt: startedAt,
                    lastActivityAt: ts,
                    pid: nil,
                    rssMB: nil,
                    cwd: wsPath.isEmpty ? nil : wsPath,
                    logPath: nil,
                    terminalHandle: termHandle,
                    worktreeId: workspaceRaw.isEmpty ? nil : workspaceRaw,
                    paneKey: term?.paneKey.isEmpty == false ? term?.paneKey : nil,
                    environment: environment,
                    commandPreview: nil
                ))
            }
        }
        return (active, Array(recent.prefix(4)))
    }

    private static func commandTokens(from raw: Any?) -> [String] {
        if let arr = raw as? [String] { return arr }
        if let str = raw as? String, !str.isEmpty {
            return str.split(whereSeparator: \.isWhitespace).map(String.init)
        }
        return []
    }

    private static func inferJobAgentAndModel(tokens: [String], tag: String) -> String {
        let joined = tokens.joined(separator: " ")
        var model = ""
        for (i, tok) in tokens.enumerated() {
            if (tok == "-m" || tok == "--model") && i + 1 < tokens.count {
                model = tokens[i + 1]
                break
            } else if tok.hasPrefix("--model=") {
                model = String(tok.dropFirst("--model=".count))
                break
            }
        }
        if joined.contains("codex") {
            return model.isEmpty ? "codex" : "codex · \(model)"
        }
        if joined.contains("claude") {
            return model.isEmpty ? "claude" : "claude · \(model)"
        }
        if let scriptTok = tokens.first(where: { $0.hasSuffix(".py") || $0.hasSuffix(".sh") }) {
            return URL(fileURLWithPath: scriptTok).lastPathComponent
        }
        return tag
    }

    private static func stripAgyPrefix(_ line: String) -> String {
        if line.hasPrefix("[agy-rounds "), let idx = line.firstIndex(of: "]") {
            return String(line[line.index(after: idx)...]).trimmingCharacters(in: .whitespaces)
        }
        return line
    }

    private static func formatSwarmBoardTail(path: String) -> String {
        let (raw, _) = readFileTailLines(atPath: path, maxLines: 6, maxBytes: 8192, maxChars: 600)
        guard !raw.isEmpty else { return "" }
        var formatted: [String] = []
        for line in raw.split(separator: "\n") {
            guard let data = line.data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                formatted.append(String(line))
                continue
            }
            let seq = (obj["seq"] as? NSNumber)?.intValue
            let from = (obj["from"] as? String) ?? (obj["author"] as? String) ?? ""
            let body = compactText((obj["body"] as? String) ?? (obj["text"] as? String) ?? (obj["message"] as? String), limit: 90)
            let prefix = [seq.map { "#\($0)" }, from.isEmpty ? nil : from].compactMap { $0 }.joined(separator: " ")
            formatted.append(prefix.isEmpty ? body : "\(prefix): \(body)")
        }
        return formatted.joined(separator: "\n")
    }

    static func scanAgyRounds(
        rootPath: String = FileManager.default.homeDirectoryForCurrentUser.path + "/.orca/bots/xixi/tools/agy-rounds",
        terminals: [OrcaTerminalInfo] = [],
        isPIDAlive: (Int) -> Bool = { pid in
            pid > 0 && (kill(pid_t(pid), 0) == 0 || errno == EPERM)
        },
        now: TimeInterval = Date().timeIntervalSince1970
    ) -> AgyScanResult {
        let fm = FileManager.default
        let runRoot = (rootPath as NSString).appendingPathComponent("run")
        var peers: [String: [String: Any]] = [:]
        let peersPath = (rootPath as NSString).appendingPathComponent("peers.json")
        if let pdata = try? Data(contentsOf: URL(fileURLWithPath: peersPath)),
           let pjson = try? JSONSerialization.jsonObject(with: pdata) as? [String: [String: Any]] {
            peers = pjson
        }

        let dirExists = fm.fileExists(atPath: runRoot)
        var projectSet = Set(peers.keys)
        if let subdirs = try? fm.contentsOfDirectory(atPath: runRoot) {
            for sub in subdirs where !sub.hasPrefix(".") {
                var isDir: ObjCBool = false
                let full = (runRoot as NSString).appendingPathComponent(sub)
                if fm.fileExists(atPath: full, isDirectory: &isDir), isDir.boolValue {
                    projectSet.insert(sub)
                }
            }
        }

        let terminalsByHandle = Dictionary(terminals.map { ($0.handle, $0) }, uniquingKeysWith: { first, _ in first })
        var active: [MonitoredTask] = []
        var recent: [MonitoredTask] = []
        var matchedHandles = Set<String>()
        var matchedPaneKeys = Set<String>()
        var roundCount = 0
        var jobCount = 0
        var daemonCount = 0
        var warnings: [String] = []

        for proj in projectSet.sorted() {
            let projDir = (runRoot as NSString).appendingPathComponent(proj)
            let peerEntry = peers[proj] ?? [:]
            let termHandle = peerEntry["terminal"] as? String
            let matchedTerm = termHandle.flatMap { terminalsByHandle[$0] }

            // 1) Round supervisor shell
            let pidPath = (projDir as NSString).appendingPathComponent("shell.pid")
            let filePID = (try? String(contentsOfFile: pidPath, encoding: .utf8))
                .flatMap { Int($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
            let peerPID = (peerEntry["pid"] as? NSNumber)?.intValue
            let shellPID = filePID ?? peerPID
            let shellAlive = shellPID.map(isPIDAlive) ?? false

            var cfgModel = "agy"
            var cfgStarted: TimeInterval?
            var cfgProjectDir = (peerEntry["project_dir"] as? String) ?? ""
            let cfgPath = (projDir as NSString).appendingPathComponent("config.json")
            if let cdata = try? Data(contentsOf: URL(fileURLWithPath: cfgPath)),
               let cfg = try? JSONSerialization.jsonObject(with: cdata) as? [String: Any] {
                if let m = cfg["model"] as? String, !m.isEmpty { cfgModel = m }
                cfgStarted = parseISOTime(cfg["started"] as? String)
                if cfgProjectDir.isEmpty { cfgProjectDir = (cfg["project_dir"] as? String) ?? "" }
            }

            var lastRoundNum: Int?
            var lastRoundStatus = ""
            let jsonlPath = (projDir as NSString).appendingPathComponent("rounds.jsonl")
            let (jsonlTail, _) = readFileTailLines(atPath: jsonlPath, maxLines: 2, maxBytes: 8192, maxChars: 1200)
            if let lastLine = jsonlTail.split(separator: "\n").last,
               let ldata = lastLine.data(using: .utf8),
               let lobj = try? JSONSerialization.jsonObject(with: ldata) as? [String: Any] {
                lastRoundNum = (lobj["round"] as? NSNumber)?.intValue
                lastRoundStatus = (lobj["status"] as? String) ?? ""
            }

            let roundsLogPath = (projDir as NSString).appendingPathComponent("rounds.log")
            let previewLines = (matchedTerm?.preview ?? "")
                .split(separator: "\n", omittingEmptySubsequences: true)
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            var lastWaitIdx: Int?
            var lastActiveIdx: Int?
            var lastActiveLine = ""
            for (idx, line) in previewLines.enumerated() {
                if line.contains("等待唤醒") {
                    lastWaitIdx = idx
                } else if line.contains("轮进行中") || line.contains("轮开始") {
                    lastActiveIdx = idx
                    lastActiveLine = line
                }
            }

            let isTurnRunning = lastActiveIdx.map { $0 > (lastWaitIdx ?? -1) } ?? false
            if shellAlive {
                roundCount += 1
                if let h = matchedTerm?.handle ?? termHandle, !h.isEmpty { matchedHandles.insert(h) }
                if let pk = matchedTerm?.paneKey, !pk.isEmpty { matchedPaneKeys.insert(pk) }

                let (roundsLogTail, roundsLogMtime) = readFileTailLines(atPath: roundsLogPath, maxLines: 6)
                let previewTail = previewLines.isEmpty ? "" : previewLines.suffix(6).joined(separator: "\n")
                let phaseText: String = {
                    if isTurnRunning { return stripAgyPrefix(lastActiveLine) }
                    if let r = lastRoundNum {
                        return lastRoundStatus.isEmpty ? "等待唤醒 · 上轮 #\(r)" : "等待唤醒 · 上轮 #\(r) (\(lastRoundStatus))"
                    }
                    return "等待唤醒"
                }()

                active.append(MonitoredTask(
                    id: "agy-round:\(proj)",
                    host: .mac,
                    hostLabel: "Mac",
                    source: .agyRound,
                    status: isTurnRunning ? .running : .waiting,
                    project: Self.canonicalProjectName(proj),
                    title: "轮次主控",
                    agentOrModel: cfgModel,
                    phaseText: phaseText,
                    logTail: previewTail.isEmpty ? roundsLogTail : previewTail,
                    startedAt: cfgStarted,
                    lastActivityAt: matchedTerm?.lastOutputAt ?? roundsLogMtime,
                    pid: shellPID,
                    rssMB: nil,
                    cwd: cfgProjectDir.isEmpty ? nil : cfgProjectDir,
                    logPath: roundsLogPath,
                    terminalHandle: matchedTerm?.handle ?? termHandle,
                    worktreeId: matchedTerm?.worktreeId,
                    paneKey: matchedTerm?.paneKey,
                    environment: nil,
                    commandPreview: "agy-rounds \(proj)"
                ))
            }

            // 2) Background jobs under `run/<proj>/jobs/*.json`
            let jobsDir = (projDir as NSString).appendingPathComponent("jobs")
            guard let jobFiles = try? fm.contentsOfDirectory(atPath: jobsDir) else { continue }
            var projHealthyByStem: [String: (tag: String, ts: TimeInterval)] = [:]
            var projRecentJobs: [(task: MonitoredTask, tag: String, finishTs: TimeInterval, swarmWarn: String?)] = []

            for fname in jobFiles where fname.hasSuffix(".json") {
                let jobPath = (jobsDir as NSString).appendingPathComponent(fname)
                guard let jdata = try? Data(contentsOf: URL(fileURLWithPath: jobPath)),
                      let job = try? JSONSerialization.jsonObject(with: jdata) as? [String: Any] else { continue }
                let tag = (job["tag"] as? String) ?? String(fname.dropLast(5))
                if tag == "inbox-watch" {
                    if ((job["status"] as? String) ?? "") == "running",
                       let p = (job["pid"] as? NSNumber)?.intValue, isPIDAlive(p) {
                        daemonCount += 1
                    }
                    continue
                }

                let rawStatus = ((job["status"] as? String) ?? "").lowercased()
                let pid = (job["pid"] as? NSNumber)?.intValue
                let childPid = (job["child_pid"] as? NSNumber)?.intValue
                let tokens = commandTokens(from: job["cmd"])
                let cmdPreview = compactText(tokens.joined(separator: " "), limit: 110)
                let cwd = job["cwd"] as? String
                let logPath = job["log"] as? String
                let startedAt = parseISOTime(job["started"] as? String)
                let endedAt = parseISOTime(job["ended"] as? String)
                let rc = (job["rc"] as? NSNumber)?.intValue
                let jsonMtime = (try? fm.attributesOfItem(atPath: jobPath)[.modificationDate] as? Date)?.timeIntervalSince1970

                // Locate multipool_swarm `--dir` if applicable
                var swarmDir: String?
                if tokens.contains(where: { $0.contains("multipool_swarm") }) {
                    for (idx, tok) in tokens.enumerated() {
                        if tok == "--dir" && idx + 1 < tokens.count {
                            swarmDir = tokens[idx + 1]
                            break
                        } else if tok.hasPrefix("--dir=") {
                            swarmDir = String(tok.dropFirst("--dir=".count))
                            break
                        }
                    }
                }

                if rawStatus == "running" || rawStatus == "starting" {
                    let alive = (pid.map(isPIDAlive) ?? false) || (childPid.map(isPIDAlive) ?? false)
                    if !alive {
                        let lostTs = endedAt ?? jsonMtime ?? 0
                        if lostTs > 0, now - lostTs <= 1800 {
                            let task = MonitoredTask(
                                id: "agy-job-lost:\(proj):\(tag)",
                                host: .mac,
                                hostLabel: "Mac",
                                source: swarmDir != nil ? .swarm : .agyJob,
                                status: .failed,
                                project: Self.canonicalProjectName(proj),
                                title: tag,
                                agentOrModel: inferJobAgentAndModel(tokens: tokens, tag: tag),
                                phaseText: "进程已丢失 (lost)",
                                logTail: logPath.map { readFileTailLines(atPath: $0).tail } ?? "",
                                startedAt: startedAt,
                                lastActivityAt: lostTs,
                                pid: pid,
                                rssMB: nil,
                                cwd: cwd,
                                logPath: logPath,
                                terminalHandle: matchedTerm?.handle ?? termHandle,
                                worktreeId: matchedTerm?.worktreeId,
                                paneKey: matchedTerm?.paneKey,
                                environment: nil,
                                commandPreview: cmdPreview
                            )
                            projRecentJobs.append((task: task, tag: tag, finishTs: lostTs, swarmWarn: nil))
                        }
                        continue
                    }

                    jobCount += 1
                    let stem = jobStem(tag)
                    let (_, jobLogMtime) = logPath.map { readFileTailLines(atPath: $0) } ?? ("", nil)
                    let healthyTs = [startedAt, jobLogMtime, jsonMtime, now].compactMap { $0 }.max() ?? now
                    if (projHealthyByStem[stem]?.ts ?? -1) < healthyTs {
                        projHealthyByStem[stem] = (tag: tag, ts: healthyTs)
                    }

                    let jobLogTail = logPath.map { readFileTailLines(atPath: $0).tail } ?? ""
                    if let sDir = swarmDir {
                        let statePath = (sDir as NSString).appendingPathComponent("state.json")
                        let specPath = (sDir as NSString).appendingPathComponent("spec.json")
                        let boardPath = (sDir as NSString).appendingPathComponent("board.jsonl")
                        var swarmStatus = "running"
                        var turnsTotal = 0
                        var memberLabels: [String] = []
                        var swarmStarted = startedAt
                        if let sdata = try? Data(contentsOf: URL(fileURLWithPath: statePath)),
                           let sjson = try? JSONSerialization.jsonObject(with: sdata) as? [String: Any] {
                            swarmStatus = (sjson["status"] as? String) ?? "running"
                            turnsTotal = (sjson["turns_total"] as? NSNumber)?.intValue ?? 0
                            swarmStarted = parseISOTime(sjson["started"] as? String) ?? startedAt
                            if let members = sjson["members"] as? [String: [String: Any]] {
                                for mName in members.keys.sorted() {
                                    let mod = (members[mName]?["model"] as? String) ?? (members[mName]?["provider"] as? String) ?? ""
                                    memberLabels.append(mod.isEmpty ? mName : "\(mName)(\(mod))")
                                }
                            }
                        }
                        var goalSnippet = ""
                        if let spData = try? Data(contentsOf: URL(fileURLWithPath: specPath)),
                           let spJson = try? JSONSerialization.jsonObject(with: spData) as? [String: Any] {
                            goalSnippet = compactText(spJson["goal"] as? String, limit: 64)
                        }
                        let boardTail = formatSwarmBoardTail(path: boardPath)
                        let boardMtime = (try? fm.attributesOfItem(atPath: boardPath)[.modificationDate] as? Date)?.timeIntervalSince1970
                        let upper = swarmStatus.uppercased()
                        let taskStatus: TaskStatus = (upper.contains("BLOCKED") || upper.contains("ESCALATE") || upper.contains("FAILED")) ? .blocked : .running
                        if taskStatus == .blocked {
                            warnings.append("Swarm \(proj)/\(tag): \(swarmStatus)")
                        }
                        let phase = ["\(turnsTotal)轮", goalSnippet].filter { !$0.isEmpty }.joined(separator: " · ")
                        active.append(MonitoredTask(
                            id: "swarm:\(proj):\(tag)",
                            host: .mac,
                            hostLabel: "Mac",
                            source: .swarm,
                            status: taskStatus,
                            project: Self.canonicalProjectName(proj),
                            title: tag,
                            agentOrModel: memberLabels.isEmpty ? "Swarm" : memberLabels.prefix(2).joined(separator: ","),
                            phaseText: phase.isEmpty ? swarmStatus : phase,
                            logTail: boardTail.isEmpty ? jobLogTail : boardTail,
                            startedAt: swarmStarted,
                            lastActivityAt: [boardMtime, jobLogMtime, swarmStarted].compactMap { $0 }.max(),
                            pid: childPid ?? pid,
                            rssMB: nil,
                            cwd: cwd,
                            logPath: fm.fileExists(atPath: boardPath) ? boardPath : logPath,
                            terminalHandle: matchedTerm?.handle ?? termHandle,
                            worktreeId: matchedTerm?.worktreeId,
                            paneKey: matchedTerm?.paneKey,
                            environment: nil,
                            commandPreview: cmdPreview
                        ))
                    } else {
                        let rawLastLine = jobLogTail.split(separator: "\n").last.map { compactText(String($0), limit: 90) } ?? ""
                        let lastLine = rawLastLine.hasPrefix("[bg ") ? "" : rawLastLine
                        let note = compactText(job["note"] as? String, limit: 70)
                        let fallback = tag.hasPrefix("handoff-") ? L("交接续跑中", "Handoff running") : L("后台运行中", "Running in background")
                        let phase = lastLine.isEmpty ? (note.isEmpty ? fallback : note) : lastLine
                        active.append(MonitoredTask(
                            id: "agy-job:\(proj):\(tag)",
                            host: .mac,
                            hostLabel: "Mac",
                            source: .agyJob,
                            status: .running,
                            project: Self.canonicalProjectName(proj),
                            title: tag,
                            agentOrModel: inferJobAgentAndModel(tokens: tokens, tag: tag),
                            phaseText: phase,
                            logTail: jobLogTail,
                            startedAt: startedAt,
                            lastActivityAt: jobLogMtime ?? startedAt,
                            pid: childPid ?? pid,
                            rssMB: nil,
                            cwd: cwd,
                            logPath: logPath,
                            terminalHandle: matchedTerm?.handle ?? termHandle,
                            worktreeId: matchedTerm?.worktreeId,
                            paneKey: matchedTerm?.paneKey,
                            environment: nil,
                            commandPreview: cmdPreview
                        ))
                    }
                } else if rawStatus == "done" || rawStatus == "failed" {
                    let finishTs = endedAt ?? jsonMtime ?? 0
                    guard finishTs > 0, now - finishTs <= 1800 else { continue }
                    if rawStatus == "done" && (rc ?? 0) == 0 {
                        let stem = jobStem(tag)
                        if (projHealthyByStem[stem]?.ts ?? -1) < finishTs {
                            projHealthyByStem[stem] = (tag: tag, ts: finishTs)
                        }
                    }
                    var finalStatus: TaskStatus = (rawStatus == "failed") ? .failed : .done
                    var phase = rc.map { $0 == 0 ? L("已结束，退出码 0（成功）", "Finished, exit 0") : L("已结束，退出码 \($0)（失败）", "Finished, exit \($0) (failed)") } ?? rawStatus
                    let (jobLogTail, _) = logPath.map { readFileTailLines(atPath: $0, maxLines: 5) } ?? ("", nil)
                    var extraLogTail = jobLogTail
                    var swarmWarn: String? = nil

                    if let sDir = swarmDir {
                        let sumPath = (sDir as NSString).appendingPathComponent("swarm_summary.json")
                        if let sdata = try? Data(contentsOf: URL(fileURLWithPath: sumPath)),
                           let sjson = try? JSONSerialization.jsonObject(with: sdata) as? [String: Any],
                           let sStatus = sjson["status"] as? String {
                            let reason = compactText(sjson["reason"] as? String, limit: 70)
                            phase = reason.isEmpty ? sStatus : "\(sStatus) · \(reason)"
                            let upper = sStatus.uppercased()
                            if (upper.contains("BLOCKED") || upper.contains("ESCALATE")) && (now - finishTs <= 900) {
                                finalStatus = .blocked
                                swarmWarn = "Swarm \(proj)/\(tag): \(sStatus)"
                            }
                            let bTail = formatSwarmBoardTail(path: (sDir as NSString).appendingPathComponent("board.jsonl"))
                            if !bTail.isEmpty { extraLogTail = bTail }
                        }
                    }

                    let task = MonitoredTask(
                        id: "agy-job-rec:\(proj):\(tag)",
                        host: .mac,
                        hostLabel: "Mac",
                        source: swarmDir != nil ? .swarm : .agyJob,
                        status: finalStatus,
                        project: Self.canonicalProjectName(proj),
                        title: tag,
                        agentOrModel: inferJobAgentAndModel(tokens: tokens, tag: tag),
                        phaseText: phase,
                        logTail: extraLogTail,
                        startedAt: startedAt,
                        lastActivityAt: finishTs,
                        pid: childPid ?? pid,
                        rssMB: nil,
                        cwd: cwd,
                        logPath: logPath,
                        terminalHandle: matchedTerm?.handle ?? termHandle,
                        worktreeId: matchedTerm?.worktreeId,
                        paneKey: matchedTerm?.paneKey,
                        environment: nil,
                        commandPreview: cmdPreview
                    )
                    projRecentJobs.append((task: task, tag: tag, finishTs: finishTs, swarmWarn: swarmWarn))
                }
            }

            // Drop failed/blocked recent jobs superseded by a newer healthy run or completed retry of the same stem
            for entry in projRecentJobs {
                if entry.task.status == .failed || entry.task.status == .blocked {
                    let stem = jobStem(entry.tag)
                    if let healthy = projHealthyByStem[stem], healthy.tag != entry.tag, healthy.ts >= entry.finishTs - 5 {
                        continue
                    }
                }
                if let warn = entry.swarmWarn {
                    warnings.append(warn)
                }
                recent.append(entry.task)
            }
        }

        let detail = dirExists
            ? L("轮次外壳 \(roundCount) · 后台作业 \(jobCount)", "\(roundCount) round shells · \(jobCount) jobs")
            : L("未配置 agy-rounds", "No agy-rounds")
        let health = CollectorHealth(
            id: "agy-rounds",
            label: "Agy/Swarm",
            reachable: dirExists,
            latencyMs: nil,
            updatedAt: now,
            activeCount: active.filter { $0.status == .running || $0.status == .blocked }.count,
            detail: daemonCount > 0 ? "\(detail)" : detail,
            warning: warnings.first
        )
        return AgyScanResult(
            active: active,
            recent: Array(recent.sorted { ($0.lastActivityAt ?? 0) > ($1.lastActivityAt ?? 0) }.prefix(8)),
            health: health,
            matchedTerminalHandles: matchedHandles,
            matchedPaneKeys: matchedPaneKeys
        )
    }

    /// "运行 2 · 待确认 1 · 未读 3": approvals/inbox questions need a decision, unread are finished replies to read.
    static func orcaCountsText(running: Int, pending: [OrcaPendingItem]) -> String {
        let urgent = pending.filter(\.isUrgent).count
        let unread = pending.count - urgent
        var zh = ["运行 \(running)"]
        var en = ["\(running) running"]
        if urgent > 0 { zh.append("待确认 \(urgent)"); en.append("\(urgent) to confirm") }
        if unread > 0 { zh.append("未读 \(unread)"); en.append("\(unread) unread") }
        return L(zh.joined(separator: " · "), en.joined(separator: " · "))
    }

    static func mergeSnapshot(
        localAgentsJSON: Data?,
        localWorktreesJSON: Data?,
        localInboxJSON: Data?,
        localTerminals: [OrcaTerminalInfo],
        localWorkersJSON: Data?,
        macLatencyMs: Int?,
        macUpdatedAt: TimeInterval,
        agyScan: AgyScanResult?,
        wslOrcaAgentsJSON: Data?,
        wslOrcaWorktreesJSON: Data?,
        wslOrcaInboxJSON: Data?,
        wslOrcaWorkersJSON: Data?,
        wslOrcaLatencyMs: Int?,
        wslOrcaUpdatedAt: TimeInterval?,
        wslOrcaError: String?,
        hasWSLEnvironment: Bool,
        remoteProbes: [String: RemoteCollector.RemoteTaskProbe],
        remoteErrors: [String: String],
        remoteUpdatedAt: [String: TimeInterval],
        dismissed: [String: TimeInterval],
        now: TimeInterval
    ) -> OrcaSnapshot {
        var snap = parseSnapshot(
            agentListJSON: localAgentsJSON,
            worktreePSJSON: localWorktreesJSON,
            inboxJSON: localInboxJSON,
            dismissed: dismissed,
            now: now
        )
        let macOrcaReachable = snap.reachable
        let macOrcaRunning = snap.running
        // agy round shells finish a turn every few minutes and Orca marks their worktree unread each time; the shell
        // is already tracked by the Agy row and the mainline board, so those are not "pending" for the owner.
        let shellDirs = Set((agyScan?.active ?? []).filter { $0.source == .agyRound }.compactMap(\.cwd))
        if !shellDirs.isEmpty {
            snap.pending.removeAll { item in
                guard item.kind == .unread, let wt = item.worktreeId else { return false }
                return shellDirs.contains { wt.hasSuffix("::" + $0) }
            }
        }
        let snapMacPending = snap.pending

        let wslOrcaSnap = parseSnapshot(
            agentListJSON: wslOrcaAgentsJSON,
            worktreePSJSON: wslOrcaWorktreesJSON,
            inboxJSON: wslOrcaInboxJSON,
            dismissed: dismissed,
            now: now
        )
        if wslOrcaSnap.reachable {
            snap.reachable = true
            for var r in wslOrcaSnap.running {
                r.environment = "wsl"
                snap.running.append(r)
            }
            for var p in wslOrcaSnap.pending {
                p.environment = "wsl"
                snap.pending.append(p)
            }
        }

        // Convert active WSL sched open asks into actionable pending entries if not dismissed
        if let wslProbe = remoteProbes["wsl"] {
            for ask in wslProbe.sched.openAsks {
                let pid = "sched-ask:\(ask.id)"
                if dismissed[pid] != nil { continue }
                snap.pending.append(OrcaPendingItem(
                    id: pid,
                    kind: .approval,
                    title: [ask.project, ask.line].filter { !$0.isEmpty }.joined(separator: " · "),
                    subtitle: "sched · \(ask.category.isEmpty ? "ask" : ask.category)",
                    preview: compactText(ask.question),
                    worktreeId: nil,
                    paneKey: nil,
                    orcaSessionId: nil,
                    messageId: nil,
                    updatedAt: wslProbe.sampledAt,
                    environment: nil
                ))
            }
        }

        let termByPane = Dictionary(localTerminals.filter { !$0.paneKey.isEmpty }.map { ($0.paneKey, $0) }, uniquingKeysWith: { a, _ in a })
        var tasks: [MonitoredTask] = agyScan?.active ?? []
        var recent: [MonitoredTask] = agyScan?.recent ?? []
        let matchedPanes = agyScan?.matchedPaneKeys ?? []

        // Mac Orca agents (dedup against running/waiting agy-rounds sharing the same paneKey)
        for agent in macOrcaRunning {
            if !agent.paneKey.isEmpty && matchedPanes.contains(agent.paneKey) {
                if let idx = tasks.firstIndex(where: { $0.paneKey == agent.paneKey }) {
                    if tasks[idx].status == .waiting {
                        tasks[idx].status = .running
                        tasks[idx].phaseText = agent.title.isEmpty ? L("运行中", "Working") : agent.title
                    }
                    if tasks[idx].worktreeId == nil && !agent.worktreeId.isEmpty {
                        tasks[idx].worktreeId = agent.worktreeId
                    }
                    tasks[idx].lastActivityAt = max(tasks[idx].lastActivityAt ?? 0, agent.updatedAt)
                }
                continue
            }
            let term = termByPane[agent.paneKey]
            let tailLines = (term?.preview ?? "").split(separator: "\n", omittingEmptySubsequences: true).suffix(5).joined(separator: "\n")
            let termCwd = (term?.worktreePath.isEmpty == false) ? term?.worktreePath : nil
            let projName = Self.canonicalProjectName(agent.workspace, repo: agent.repo, cwd: termCwd, title: agent.title)
            let cleanTitle = agent.title.isEmpty ? (agent.repo.isEmpty ? projName : agent.repo) : agent.title
            tasks.append(MonitoredTask(
                id: "orca-mac:\(agent.id)",
                host: .mac,
                hostLabel: "Mac",
                source: .orcaAgent,
                status: .running,
                project: projName.isEmpty ? agent.workspace : projName,
                title: cleanTitle,
                agentOrModel: agent.agentType,
                phaseText: Self.agentPhaseText(
                    lastMessage: agent.lastAssistantMessage,
                    toolName: agent.toolName,
                    toolInput: agent.toolInput,
                    workingMode: agent.workingMode,
                    termPreview: term?.preview,
                    termTitle: term?.title,
                    agentTitle: agent.title,
                    projectName: projName
                ),
                logTail: tailLines,
                startedAt: nil,
                lastActivityAt: term?.lastOutputAt ?? agent.updatedAt,
                pid: nil,
                rssMB: nil,
                cwd: term?.worktreePath.isEmpty == false ? term?.worktreePath : nil,
                logPath: nil,
                terminalHandle: term?.handle,
                worktreeId: agent.worktreeId.isEmpty ? nil : agent.worktreeId,
                paneKey: agent.paneKey.isEmpty ? nil : agent.paneKey,
                environment: nil,
                commandPreview: term?.title
            ))
        }

        func baseAgentFamily(_ s: String) -> String {
            let low = s.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if low.contains("claude") { return "claude" }
            if low.contains("codex") || low.contains("gpt") { return "codex" }
            if low.contains("antigravity") || low.contains("agy") { return "antigravity" }
            return low.split(separator: "/").first.map(String.init) ?? low
        }
        var consumedAgentIDsByHost: [TaskHost: Set<String>] = [:]
        func isDuplicateWorker(_ w: MonitoredTask, against existing: [MonitoredTask]) -> Bool {
            if let th = w.terminalHandle, !th.isEmpty, existing.contains(where: { $0.terminalHandle == th }) {
                return true
            }
            if let pk = w.paneKey, !pk.isEmpty, existing.contains(where: { $0.paneKey == pk }) {
                return true
            }
            guard let wid = w.worktreeId, !wid.isEmpty else { return false }
            let wFam = baseAgentFamily(w.agentOrModel)
            let consumed = consumedAgentIDsByHost[w.host] ?? []
            if let matched = existing.first(where: { e in
                guard (e.source == .orcaAgent || e.source == .wslAgent),
                      !consumed.contains(e.id),
                      e.worktreeId == wid,
                      baseAgentFamily(e.agentOrModel) == wFam else { return false }
                let isStructuredAgent = (e.terminalHandle == nil || (e.paneKey ?? "").hasPrefix("structured-agent-session-"))
                return isStructuredAgent
            }) {
                consumedAgentIDsByHost[w.host, default: []].insert(matched.id)
                return true
            }
            return false
        }

        let termByHandle = Dictionary(localTerminals.map { ($0.handle, $0) }, uniquingKeysWith: { a, _ in a })
        let localWorktreeMeta = Self.parseWorktreeMeta(localWorktreesJSON)
        let localWorkers = parseWorkers(
            localWorkersJSON,
            host: .mac,
            hostLabel: "Mac",
            environment: nil,
            terminalsByHandle: termByHandle,
            worktreeMetaById: localWorktreeMeta,
            now: now
        )
        let macSnapshotBeforeWorkers = tasks.filter { $0.host == .mac }
        for w in localWorkers.active where !isDuplicateWorker(w, against: macSnapshotBeforeWorkers) {
            tasks.append(w)
        }
        recent.append(contentsOf: localWorkers.recent)

        // WSL Orca agents + workers
        if wslOrcaSnap.reachable {
            for agent in wslOrcaSnap.running {
                let wslProj = Self.canonicalProjectName(agent.workspace, repo: agent.repo, title: agent.title)
                tasks.append(MonitoredTask(
                    id: "orca-wsl:\(agent.id)",
                    host: .wsl,
                    hostLabel: "WSL",
                    source: .wslAgent,
                    status: .running,
                    project: wslProj.isEmpty ? agent.workspace : wslProj,
                    title: agent.title.isEmpty ? agent.repo : agent.title,
                    agentOrModel: agent.agentType,
                    phaseText: Self.agentPhaseText(
                        lastMessage: agent.lastAssistantMessage,
                        toolName: agent.toolName,
                        toolInput: agent.toolInput,
                        workingMode: agent.workingMode,
                        termPreview: nil,
                        termTitle: nil,
                        agentTitle: agent.title,
                        projectName: wslProj
                    ),
                    logTail: "",
                    startedAt: nil,
                    lastActivityAt: agent.updatedAt,
                    pid: nil,
                    rssMB: nil,
                    cwd: nil,
                    logPath: nil,
                    terminalHandle: nil,
                    worktreeId: agent.worktreeId.isEmpty ? nil : agent.worktreeId,
                    paneKey: agent.paneKey.isEmpty ? nil : agent.paneKey,
                    environment: "wsl",
                    commandPreview: nil
                ))
            }
            let wslWorktreeMeta = Self.parseWorktreeMeta(wslOrcaWorktreesJSON)
            let wslWorkers = parseWorkers(
                wslOrcaWorkersJSON,
                host: .wsl,
                hostLabel: "WSL",
                environment: "wsl",
                worktreeMetaById: wslWorktreeMeta,
                now: now
            )
            let wslSnapshotBeforeWorkers = tasks.filter { $0.host == .wsl }
            for w in wslWorkers.active where !isDuplicateWorker(w, against: wslSnapshotBeforeWorkers) {
                tasks.append(w)
            }
            recent.append(contentsOf: wslWorkers.recent)
        }

        // SSH remote probes (WSL processes + agydisp + sched)
        for host in remoteProbes.keys.sorted() {
            guard let probe = remoteProbes[host] else { continue }
            let isWSL = (host.lowercased() == "wsl")
            let tHost: TaskHost = isWSL ? .wsl : .remote
            let hLabel = isWSL ? "WSL" : RemoteCollector.displayName(for: host)

            for item in probe.tasks {
                let modelStr = [item.agent, item.model, item.effort].filter { !$0.isEmpty }.joined(separator: " · ")
                let phase: String = {
                    if !item.childStep.isEmpty {
                        return Self.friendlySubprocessPhase(item.childStep)
                    }
                    if let lastLine = item.logTail.split(separator: "\n").last {
                        return compactText(String(lastLine), limit: 90)
                    }
                    if item.outBytes > 0 {
                        return L("输出 \(item.outBytes) B", "Output \(item.outBytes) B")
                    }
                    if item.logPath != nil {
                        return L("等待首段输出", "Awaiting output")
                    }
                    let agentLow = item.agent.lowercased()
                    if ["claude", "codex", "dsh", "agy"].contains(where: { agentLow.contains($0) }) {
                        return L("模型处理中", "Model processing")
                    }
                    if !item.command.isEmpty {
                        return Self.friendlySubprocessPhase(item.command)
                    }
                    return L("后台任务运行中", "Background task running")
                }()
                let hintStr = [item.cwd, item.childStep, item.command].joined(separator: " ")
                let useCwdForProj = item.project.isEmpty
                    || ProjectRegistry.isGenericProjectToken(item.project)
                    || item.cwd.lowercased().contains(item.project.lowercased())
                let projName = Self.canonicalProjectName(
                    item.project.isEmpty ? hLabel : item.project,
                    hint: hintStr,
                    cwd: useCwdForProj ? item.cwd : nil
                )
                tasks.append(MonitoredTask(
                    id: "ssh:\(host):\(item.id)",
                    host: tHost,
                    hostLabel: hLabel,
                    source: .wslAgent,
                    status: .running,
                    project: projName,
                    title: item.title,
                    agentOrModel: modelStr.isEmpty ? item.kind : modelStr,
                    phaseText: phase,
                    logTail: item.logTail,
                    startedAt: item.startedAt,
                    lastActivityAt: item.lastOutputAt ?? item.startedAt,
                    pid: item.pid,
                    rssMB: item.rssMB,
                    cwd: item.cwd.isEmpty ? nil : item.cwd,
                    logPath: item.logPath,
                    terminalHandle: nil,
                    worktreeId: nil,
                    paneKey: nil,
                    environment: nil,
                    commandPreview: item.command
                ))
            }

            for r in probe.sched.activeRuns {
                let modelStr = [r.agent, r.model, r.effort].filter { !$0.isEmpty }.joined(separator: " · ")
                tasks.append(MonitoredTask(
                    id: "sched:\(host):\(r.id)",
                    host: tHost,
                    hostLabel: hLabel,
                    source: .wslSched,
                    status: .running,
                    project: Self.canonicalProjectName(r.project),
                    title: r.title,
                    agentOrModel: modelStr.isEmpty ? "sched" : modelStr,
                    phaseText: r.childStep.isEmpty ? "sched running" : r.childStep,
                    logTail: r.logTail,
                    startedAt: r.startedAt,
                    lastActivityAt: r.lastOutputAt,
                    pid: r.pid,
                    rssMB: nil,
                    cwd: nil,
                    logPath: nil,
                    terminalHandle: nil,
                    worktreeId: nil,
                    paneKey: nil,
                    environment: nil,
                    commandPreview: r.command
                ))
            }

            for item in probe.recentTasks + probe.sched.recentRuns {
                let hintStr = [item.cwd, item.childStep, item.command].joined(separator: " ")
                let tStatus: TaskStatus = item.status == "failed" ? .failed : .done
                recent.append(MonitoredTask(
                    id: "ssh-rec:\(host):\(item.id)",
                    host: tHost,
                    hostLabel: hLabel,
                    source: item.kind == "sched" ? .wslSched : .wslAgent,
                    status: tStatus,
                    project: Self.canonicalProjectName(item.project.isEmpty ? hLabel : item.project, hint: hintStr),
                    title: item.title,
                    agentOrModel: [item.agent, item.model].filter { !$0.isEmpty }.joined(separator: " · "),
                    phaseText: item.childStep,
                    logTail: item.logTail,
                    startedAt: item.startedAt,
                    lastActivityAt: item.lastOutputAt ?? item.startedAt,
                    pid: item.pid,
                    rssMB: item.rssMB,
                    cwd: item.cwd.isEmpty ? nil : item.cwd,
                    logPath: item.logPath,
                    terminalHandle: nil,
                    worktreeId: nil,
                    paneKey: nil,
                    environment: nil,
                    commandPreview: item.command
                ))
            }
        }

        // Collectors health list
        var collectors: [CollectorHealth] = []
        collectors.append(CollectorHealth(
            id: "mac-orca",
            label: "Mac Orca",
            reachable: macOrcaReachable,
            latencyMs: macLatencyMs,
            updatedAt: macUpdatedAt > 0 ? macUpdatedAt : nil,
            activeCount: macOrcaRunning.count,
            detail: macOrcaReachable
                ? Self.orcaCountsText(running: macOrcaRunning.count, pending: snapMacPending)
                : L("离线", "Offline"),
            warning: macOrcaReachable ? nil : L("Mac Orca CLI 无响应", "Mac Orca CLI unreachable")
        ))
        if let agyScan {
            collectors.append(agyScan.health)
        }
        if hasWSLEnvironment {
            collectors.append(CollectorHealth(
                id: "wsl-orca",
                label: "WSL Orca",
                reachable: wslOrcaSnap.reachable,
                latencyMs: wslOrcaLatencyMs,
                updatedAt: wslOrcaUpdatedAt,
                activeCount: wslOrcaSnap.runningCount,
                detail: wslOrcaSnap.reachable
                    ? Self.orcaCountsText(running: wslOrcaSnap.runningCount, pending: wslOrcaSnap.pending)
                    : L("离线", "Offline"),
                warning: wslOrcaSnap.reachable ? nil : wslOrcaError
            ))
        }

        if let wslProbe = remoteProbes["wsl"] {
            let activeWSL = wslProbe.tasks.count + wslProbe.sched.activeRuns.count
            let hubText = wslProbe.sched.present ? (wslProbe.sched.hubAlive ? L("调度器在线", "scheduler up") : L("调度器停了", "scheduler down")) : L("没有调度器", "no scheduler")
            collectors.append(CollectorHealth(
                id: "wsl-tasks",
                label: L("WSL 运行态", "WSL Runtime"),
                reachable: true,
                latencyMs: wslProbe.latencyMs,
                updatedAt: remoteUpdatedAt["wsl"] ?? wslProbe.sampledAt,
                activeCount: activeWSL,
                detail: L("工作进程 \(wslProbe.laneProcCount) · 工作目录 \(wslProbe.laneCount) · \(hubText)", "\(wslProbe.laneProcCount) processes · \(wslProbe.laneCount) work dirs · \(hubText)"),
                warning: wslProbe.sched.warnings.first
            ))
            snap.wslSummary = WSLHostSummary(
                host: "wsl",
                reachable: true,
                updatedAt: remoteUpdatedAt["wsl"] ?? wslProbe.sampledAt,
                memFreeGB: wslProbe.vitals.memFreeGB,
                memTotalGB: wslProbe.vitals.memTotalGB,
                rootDiskFreeGB: wslProbe.vitals.rootDiskFreeGB,
                scratchDiskFreeGB: wslProbe.vitals.scratchDiskFreeGB,
                coresFree: wslProbe.vitals.coresFree,
                load1m: wslProbe.vitals.load1m,
                schedHubAlive: wslProbe.sched.hubAlive,
                schedStateAgeSec: wslProbe.sched.stateAgeSec,
                schedBudgetText: wslProbe.sched.budgetText,
                warnings: wslProbe.sched.warnings,
                error: nil
            )
        } else if let err = remoteErrors["wsl"] {
            collectors.append(CollectorHealth(
                id: "wsl-tasks",
                label: L("WSL 运行态", "WSL Runtime"),
                reachable: false,
                latencyMs: nil,
                updatedAt: remoteUpdatedAt["wsl"],
                activeCount: 0,
                detail: L("离线", "Offline"),
                warning: L("WSL 探针失败: ", "WSL probe failed: ") + err
            ))
            snap.wslSummary = WSLHostSummary(
                host: "wsl",
                reachable: false,
                updatedAt: remoteUpdatedAt["wsl"] ?? now,
                memFreeGB: nil,
                memTotalGB: nil,
                rootDiskFreeGB: nil,
                scratchDiskFreeGB: nil,
                coresFree: nil,
                load1m: nil,
                schedHubAlive: false,
                schedStateAgeSec: nil,
                schedBudgetText: nil,
                warnings: [],
                error: err
            )
        }

        // Additional non-WSL remote probes if explicitly configured
        for host in Set(remoteProbes.keys).union(remoteErrors.keys).sorted() where host != "wsl" {
            if let probe = remoteProbes[host] {
                collectors.append(CollectorHealth(
                    id: "remote-\(host)",
                    label: RemoteCollector.displayName(for: host),
                    reachable: true,
                    latencyMs: probe.latencyMs,
                    updatedAt: remoteUpdatedAt[host] ?? probe.sampledAt,
                    activeCount: probe.tasks.count + probe.sched.activeRuns.count,
                    detail: L("工作进程 \(probe.laneProcCount) · 工作目录 \(probe.laneCount)", "\(probe.laneProcCount) processes · \(probe.laneCount) work dirs"),
                    warning: probe.sched.warnings.first
                ))
            } else if let err = remoteErrors[host] {
                collectors.append(CollectorHealth(
                    id: "remote-\(host)",
                    label: RemoteCollector.displayName(for: host),
                    reachable: false,
                    latencyMs: nil,
                    updatedAt: remoteUpdatedAt[host],
                    activeCount: 0,
                    detail: L("离线", "Offline"),
                    warning: err
                ))
            }
        }

        let statusRank: (TaskStatus) -> Int = {
            switch $0 {
            case .blocked: return 0
            case .running: return 1
            case .waiting: return 2
            case .failed: return 3
            case .done: return 4
            }
        }
        snap.tasks = tasks.sorted { a, b in
            let ra = statusRank(a.status), rb = statusRank(b.status)
            if ra != rb { return ra < rb }
            let ta = a.startedAt ?? a.lastActivityAt ?? 0
            let tb = b.startedAt ?? b.lastActivityAt ?? 0
            if ta != tb { return ta > tb }
            return a.id < b.id
        }
        snap.recentTasks = Array(recent.sorted { a, b in
            let fa = (a.status == .blocked || a.status == .failed) ? 0 : 1
            let fb = (b.status == .blocked || b.status == .failed) ? 0 : 1
            if fa != fb { return fa < fb }
            return (a.lastActivityAt ?? 0) > (b.lastActivityAt ?? 0)
        }.prefix(12))
        snap.collectors = collectors

        let pendingRank: (OrcaPendingKind) -> Int = {
            switch $0 {
            case .approval: return 0
            case .inbox: return 1
            case .unread, .botAlert: return 2
            }
        }
        var remoteStatuses: [AgentStatusItem] = []
        var remoteProjects: [AgentProjectSummary] = []
        for host in remoteProbes.keys.sorted() {
            guard let probe = remoteProbes[host] else { continue }
            let tHost: TaskHost = host.lowercased() == "wsl" ? .wsl : .remote
            if let sData = probe.agentStatusesJSON {
                remoteStatuses.append(contentsOf: Self.parseAgentStatuses(
                    data: sData, now: now, hostOverride: tHost, checkLocalPID: false
                ))
            }
            if let pData = probe.agentProjectsJSON {
                remoteProjects.append(contentsOf: Self.parseAgentProjects(
                    data: pData, now: now, hostOverride: tHost, checkLocalPID: false
                ))
            }
        }
        snap.running.sort { $0.updatedAt > $1.updatedAt }
        snap.pending = snap.pending.sorted { a, b in
            let ra = pendingRank(a.kind), rb = pendingRank(b.kind)
            if ra != rb { return ra < rb }
            return a.updatedAt > b.updatedAt
        }
        snap.collectors = Self.reconcileCollectorCounts(collectors: snap.collectors, tasks: snap.tasks)
        if !remoteStatuses.isEmpty || !remoteProjects.isEmpty {
            return Self.withBotAlertsAndStatuses(
                snap, alerts: [], statuses: remoteStatuses, projectSummaries: remoteProjects, now: now
            )
        }
        return snap
    }

    static func reconcileCollectorCounts(collectors: [CollectorHealth], tasks: [MonitoredTask]) -> [CollectorHealth] {
        let live = tasks.filter { $0.status == .running && !isResidentBotTask($0) }
        return collectors.map { col in
            guard col.reachable else { return col }
            var updated = col
            switch col.id {
            case "mac-orca":
                updated.activeCount = live.filter {
                    $0.host == .mac && ($0.source == .orcaAgent || $0.source == .orcaWorker || $0.source == .agentReport)
                }.count
            case "agy-rounds":
                updated.activeCount = live.filter {
                    $0.source == .agyRound || $0.source == .agyJob || $0.source == .swarm
                }.count
            case "wsl-orca":
                updated.activeCount = live.filter {
                    $0.host == .wsl && ($0.source == .orcaWorker || $0.id.hasPrefix("orca-wsl:"))
                }.count
            case "wsl-tasks":
                updated.activeCount = live.filter {
                    $0.host == .wsl && ($0.id.hasPrefix("ssh:wsl:") || $0.source == .wslSched || ($0.source == .agentReport && !$0.id.hasPrefix("orca-wsl:")))
                }.count
            default:
                if col.id.hasPrefix("remote-") {
                    let h = String(col.id.dropFirst("remote-".count))
                    updated.activeCount = live.filter {
                        $0.host == .remote && ($0.id.hasPrefix("ssh:\(h):") || $0.id.hasPrefix("sched:\(h):"))
                    }.count
                }
            }
            return updated
        }
    }

    /// Same payload as `boardInputsJSON()`, fetched synchronously (for `--debug-board`).
    static func liveBoardInputsSync() -> Data {
        let group = DispatchGroup()
        let q = DispatchQueue.global(qos: .utility)
        var wt: Data?, wk: Data?, wwt: Data?, wwk: Data?
        var probe: RemoteCollector.RemoteTaskProbe?
        group.enter(); q.async { wt = runOrca(["worktree", "ps", "--limit", "200", "--json"], timeout: 8); group.leave() }
        group.enter(); q.async { wk = runOrca(["orchestration", "worker-list", "--json"], timeout: 8); group.leave() }
        group.enter(); q.async { wwt = runOrca(["worktree", "ps", "--environment", "wsl", "--limit", "200", "--json"], timeout: 8); group.leave() }
        group.enter(); q.async { wwk = runOrca(["orchestration", "worker-list", "--environment", "wsl", "--json"], timeout: 8); group.leave() }
        group.enter(); q.async {
            if case .success(let p) = RemoteCollector.pullTasks(host: "wsl", timeout: 10) { probe = p }
            group.leave()
        }
        group.wait()
        func result(_ data: Data?, _ key: String) -> Any {
            guard let data, let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let res = root["result"] as? [String: Any] else { return [] }
            return res[key] ?? []
        }
        func raw(_ data: Data?) -> Any { data.flatMap { try? JSONSerialization.jsonObject(with: $0) } ?? [] }
        let payload: [String: Any] = [
            "mac_worktrees": result(wt, "worktrees"), "mac_workers": result(wk, "workers"),
            "wsl_worktrees": result(wwt, "worktrees"), "wsl_workers": result(wwk, "workers"),
            "wsl_lanes": raw(probe?.lanesJSON), "sched_runs": raw(probe?.schedRunsJSON),
        ]
        return (try? JSONSerialization.data(withJSONObject: payload)) ?? Data("{}".utf8)
    }

    static func collectLiveSnapshotSync() -> OrcaSnapshot {
        let concurrent = DispatchQueue.global(qos: .utility)
        let localGroup = DispatchGroup()
        let tLocalStart = DispatchTime.now().uptimeNanoseconds
        var localAgents: Data?
        var localWorktrees: Data?
        var localInbox: Data?
        var localTermsData: Data?
        var localWorkers: Data?

        localGroup.enter(); concurrent.async { localAgents = runOrca(["agent", "list", "--json"], timeout: 4.5); localGroup.leave() }
        localGroup.enter(); concurrent.async { localWorktrees = runOrca(["worktree", "ps", "--limit", "200", "--json"], timeout: 4.5); localGroup.leave() }
        localGroup.enter(); concurrent.async { localInbox = runOrca(["orchestration", "inbox", "--json"], timeout: 4.5); localGroup.leave() }
        localGroup.enter(); concurrent.async { localTermsData = runOrca(["terminal", "list", "--json"], timeout: 4.5); localGroup.leave() }
        localGroup.enter(); concurrent.async { localWorkers = runOrca(["orchestration", "worker-list", "--json"], timeout: 4.5); localGroup.leave() }
        localGroup.wait()

        let localEnd = Date().timeIntervalSince1970
        let macLatencyMs = Int((DispatchTime.now().uptimeNanoseconds - tLocalStart) / 1_000_000)
        let terminals = parseTerminals(localTermsData)
        let agyScan = scanAgyRounds(terminals: terminals, now: localEnd)
        let omittedEnvs = parseOmittedEnvironments(localAgents)
        let hasWSL = omittedEnvs.isEmpty ? true : omittedEnvs.contains("wsl")

        let remoteGroup = DispatchGroup()
        let tRemoteStart = DispatchTime.now().uptimeNanoseconds
        var wslAgents: Data?
        var wslWorktrees: Data?
        var wslInbox: Data?
        var wslWorkers: Data?

        if hasWSL {
            remoteGroup.enter(); concurrent.async { wslAgents = runOrca(["agent", "list", "--environment", "wsl", "--json"], timeout: 4.5); remoteGroup.leave() }
            remoteGroup.enter(); concurrent.async { wslWorktrees = runOrca(["worktree", "ps", "--environment", "wsl", "--limit", "200", "--json"], timeout: 4.5); remoteGroup.leave() }
            remoteGroup.enter(); concurrent.async { wslInbox = runOrca(["orchestration", "inbox", "--environment", "wsl", "--json"], timeout: 4.5); remoteGroup.leave() }
            remoteGroup.enter(); concurrent.async { wslWorkers = runOrca(["orchestration", "worker-list", "--environment", "wsl", "--json"], timeout: 4.5); remoteGroup.leave() }
        }

        let probeLock = NSLock()
        var probes: [String: RemoteCollector.RemoteTaskProbe] = [:]
        var probeErrors: [String: String] = [:]
        var probeUpdated: [String: TimeInterval] = [:]
        for host in RemoteCollector.taskHosts() {
            remoteGroup.enter()
            concurrent.async {
                let res = RemoteCollector.pullTasks(host: host, timeout: 8.0)
                let ts = Date().timeIntervalSince1970
                probeLock.lock()
                probeUpdated[host] = ts
                switch res {
                case .success(let p): probes[host] = p
                case .failure(let e): probeErrors[host] = e.message
                }
                probeLock.unlock()
                remoteGroup.leave()
            }
        }
        remoteGroup.wait()

        let now = Date().timeIntervalSince1970
        let remoteMs = Int((DispatchTime.now().uptimeNanoseconds - tRemoteStart) / 1_000_000)
        let merged = mergeSnapshot(
            localAgentsJSON: localAgents,
            localWorktreesJSON: localWorktrees,
            localInboxJSON: localInbox,
            localTerminals: terminals,
            localWorkersJSON: localWorkers,
            macLatencyMs: macLatencyMs,
            macUpdatedAt: localEnd,
            agyScan: agyScan,
            wslOrcaAgentsJSON: wslAgents,
            wslOrcaWorktreesJSON: wslWorktrees,
            wslOrcaInboxJSON: wslInbox,
            wslOrcaWorkersJSON: wslWorkers,
            wslOrcaLatencyMs: hasWSL ? remoteMs : nil,
            wslOrcaUpdatedAt: hasWSL ? now : nil,
            wslOrcaError: (hasWSL && wslAgents == nil) ? L("WSL Orca 无响应", "WSL Orca offline") : nil,
            hasWSLEnvironment: hasWSL,
            remoteProbes: probes,
            remoteErrors: probeErrors,
            remoteUpdatedAt: probeUpdated,
            dismissed: [:],
            now: now
        )
        let localAlerts = Self.parseBotAlerts(
            alertsData: try? Data(contentsOf: Self.botAlertsURL),
            ackData: try? Data(contentsOf: Self.botAlertsAckURL),
            now: now
        )
        let localStatuses = Self.parseAgentStatuses(data: try? Data(contentsOf: Self.botStatusURL), now: now)
        let localProjects = Self.parseAgentProjects(data: try? Data(contentsOf: Self.botProjectsURL), now: now)
        return withBotAlertsAndStatuses(
            merged, alerts: localAlerts, statuses: localStatuses, projectSummaries: localProjects, now: now
        )
    }
}

// MARK: - Bot alerts (`~/.local/lib/orca-bot-shared/hud-alerts.json`, written by `notify-owner --hud`)

extension OrcaMonitor {
    /// Posted by `notify-owner --hud` after it rewrites hud-alerts.json; VibeDeck re-reads the file immediately.
    static let botAlertsUpdatedNotification = Notification.Name("io.github.xixilys.vibedeck.alertsUpdated")
    static let maxBotAlerts = 20

    /// Shared bot directory; `NOTIFY_OWNER_STATE_DIR` overrides it (same variable as the CLI, for offline tests).
    static var botSharedDirectory: URL {
        if let override = ProcessInfo.processInfo.environment["NOTIFY_OWNER_STATE_DIR"], !override.isEmpty {
            return URL(fileURLWithPath: (override as NSString).expandingTildeInPath, isDirectory: true)
        }
        return FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".local/lib/orca-bot-shared", isDirectory: true)
    }
    static var botAlertsURL: URL { botSharedDirectory.appendingPathComponent("hud-alerts.json") }
    static var botAlertsAckURL: URL { botSharedDirectory.appendingPathComponent("hud-alerts-ack.json") }
    static var botStatusURL: URL { botSharedDirectory.appendingPathComponent("hud-status.json") }
    static var botProjectsURL: URL { botSharedDirectory.appendingPathComponent("hud-projects.json") }

    /// Unacked, unexpired bot alerts as pending items, urgent first then newest first, at most `maxBotAlerts`.
    static func parseBotAlerts(alertsData: Data?, ackData: Data?, now: TimeInterval) -> [OrcaPendingItem] {
        guard let alertsData,
              let root = try? JSONSerialization.jsonObject(with: alertsData) as? [String: Any],
              let rawItems = root["items"] as? [[String: Any]] else { return [] }
        let acks = parseBotAlertAcks(ackData)
        func str(_ d: [String: Any], _ k: String) -> String? {
            if let s = d[k] as? String { return s.isEmpty ? nil : s }
            if let n = d[k] as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID() { return n.stringValue }
            return nil
        }
        func num(_ d: [String: Any], _ k: String) -> TimeInterval? {
            guard let n = d[k] as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID(), n.doubleValue.isFinite else { return nil }
            return n.doubleValue
        }
        var out: [OrcaPendingItem] = []
        var seen = Set<String>()
        for raw in rawItems {
            guard let id = str(raw, "id"), !seen.contains(id) else { continue }
            let title = str(raw, "title") ?? ""
            let body = str(raw, "body") ?? ""
            guard !title.isEmpty || !body.isEmpty else { continue }
            let created = num(raw, "created_at") ?? now
            let expires = num(raw, "expires_at")
            if let expires, expires <= now { continue }
            let dedup = str(raw, "dedup_key") ?? id
            // Strict version compare: an ack hides only alerts created at or before it. `notify-owner` stamps every
            // resend with a fresh id and a created_at strictly above any ack of its key, so a resend 0.2 s after
            // 「已读」 is visible at once (the old `created - 1` slack swallowed it).
            if let ackAt = acks.ids[id], ackAt >= created { continue }
            if let ackAt = acks.dedupKeys[dedup], ackAt >= created { continue }
            seen.insert(id)
            let t = raw["target"] as? [String: Any] ?? [:]
            let target = BotAlertTarget(
                kind: str(t, "kind"), bot: str(t, "bot"), chatId: str(t, "chat_id"), itemId: str(t, "item_id"),
                worktreeId: str(t, "worktree_id"), paneKey: str(t, "pane_key"), terminalHandle: str(t, "terminal_handle"),
                environment: str(t, "environment"), orcaURL: str(t, "orca_url"),
                filePath: str(t, "file_path"), cwd: str(t, "cwd"),
                appBundleId: str(t, "app_bundle_id"), conversationId: str(t, "conversation_id")
            )
            let source = str(raw, "source") ?? "bot"
            let label = str(raw, "source_label") ?? source
            let urgent = (str(raw, "priority") ?? "normal").lowercased() == "urgent"
            let badge = String((str(raw, "badge") ?? (urgent ? L("重要", "Alert") : L("通知", "Note"))).prefix(8))
            let sticky = max(0, min(3600, num(raw, "sticky_pill_sec") ?? 45))
            let kind = str(raw, "kind") ?? (urgent ? "decision" : "info")
            let project = str(raw, "project").map { Self.canonicalProjectName($0) }
            let options = (raw["options"] as? [String])?.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty } ?? []
            let sound = str(raw, "sound") ?? "auto"
            let filePath = str(raw, "file_path") ?? target.filePath
            let info = BotAlertInfo(
                dedupKey: dedup, source: source, sourceLabel: label, urgent: urgent, badge: badge,
                createdAt: created, expiresAt: expires, stickyPillSec: sticky, target: target,
                kind: kind, project: project, options: options, sound: sound, filePath: filePath
            )
            let subHead = [project, label, badge].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
            out.append(OrcaPendingItem(
                id: "bot:\(id)",
                kind: .botAlert,
                title: title.isEmpty ? body : title,
                subtitle: subHead,
                preview: title.isEmpty ? "" : body,
                worktreeId: target.worktreeId,
                paneKey: target.paneKey,
                orcaSessionId: nil,
                messageId: nil,
                updatedAt: created,
                environment: target.environment,
                botAlert: info
            ))
        }
        // Collapse superseded rounds sharing `(canonicalProjectKey, jobStem(dedupKey))`:
        // 1) A newer `done` alert supersedes older `blocked`/`error` alerts of the same stem.
        // 2) Multiple urgent alerts of the same stem keep only the newest round.
        var newestDoneByStem: [String: TimeInterval] = [:]
        var newestUrgentByStem: [String: (createdAt: TimeInterval, id: String)] = [:]
        for item in out {
            guard let info = item.botAlert else { continue }
            let stem = jobStem(info.dedupKey)
            guard !stem.isEmpty else { continue }
            let pKey = canonicalProjectKey(info.project ?? item.title)
            let groupKey = "\(pKey)\u{0}\(stem)"
            if info.kind.lowercased() == "done" {
                newestDoneByStem[groupKey] = max(newestDoneByStem[groupKey] ?? -Double.infinity, info.createdAt)
            }
            if info.urgent {
                if let prev = newestUrgentByStem[groupKey] {
                    if info.createdAt > prev.createdAt || (info.createdAt == prev.createdAt && item.id > prev.id) {
                        newestUrgentByStem[groupKey] = (info.createdAt, item.id)
                    }
                } else {
                    newestUrgentByStem[groupKey] = (info.createdAt, item.id)
                }
            }
        }
        out = out.filter { item in
            guard let info = item.botAlert else { return true }
            let stem = jobStem(info.dedupKey)
            guard !stem.isEmpty else { return true }
            let pKey = canonicalProjectKey(info.project ?? item.title)
            let groupKey = "\(pKey)\u{0}\(stem)"
            let lowerKind = info.kind.lowercased()
            if (lowerKind == "blocked" || lowerKind == "error"),
               let doneAt = newestDoneByStem[groupKey], doneAt > info.createdAt {
                return false
            }
            if info.urgent, let winner = newestUrgentByStem[groupKey], winner.id != item.id {
                return false
            }
            return true
        }
        out.sort { a, b in
            let ua = a.isUrgentBotAlert, ub = b.isUrgentBotAlert
            if ua != ub { return ua }
            return a.updatedAt > b.updatedAt
        }
        return Array(out.prefix(maxBotAlerts))
    }

    static func parseAgentStatuses(
        data: Data?,
        now: TimeInterval,
        hostOverride: TaskHost? = nil,
        checkLocalPID: Bool = true,
        isPIDAlive: (Int) -> Bool = { pid in pid > 0 && (kill(pid_t(pid), 0) == 0 || errno == EPERM) }
    ) -> [AgentStatusItem] {
        guard let data,
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let rawItems = root["items"] as? [[String: Any]] else { return [] }
        func str(_ d: [String: Any], _ k: String) -> String? {
            if let s = d[k] as? String { return s.isEmpty ? nil : s }
            return nil
        }
        func num(_ d: [String: Any], _ k: String) -> TimeInterval? {
            guard let n = d[k] as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID(), n.doubleValue.isFinite else { return nil }
            return n.doubleValue
        }
        var out: [AgentStatusItem] = []
        var seen = Set<String>()
        for raw in rawItems {
            guard let id = str(raw, "id"), !seen.contains(id) else { continue }
            let expires = num(raw, "expires_at")
            if let expires, expires <= now { continue }
            let hostStr = (str(raw, "host") ?? "mac").lowercased()
            let parsedHost: TaskHost = hostStr == "wsl" ? .wsl : (hostStr == "remote" ? .remote : .mac)
            let host: TaskHost = hostOverride ?? parsedHost
            let pid = (raw["pid"] as? NSNumber).flatMap { CFGetTypeID($0) != CFBooleanGetTypeID() ? $0.intValue : nil }
            if checkLocalPID, host == .mac, let pid, pid > 0, !isPIDAlive(pid) { continue }
            seen.insert(id)
            let stRaw = (str(raw, "state") ?? "running").lowercased()
            let state: TaskStatus = {
                switch stRaw {
                case "waiting": return .waiting
                case "blocked": return .blocked
                case "failed": return .failed
                case "done": return .done
                default: return .running
                }
            }()
            let t = raw["target"] as? [String: Any] ?? [:]
            let cwd = str(raw, "cwd") ?? str(t, "cwd")
            out.append(AgentStatusItem(
                id: id,
                project: Self.canonicalProjectName(str(raw, "project") ?? "General", cwd: checkLocalPID ? cwd : nil),
                lane: str(raw, "lane") ?? "main",
                state: state,
                summary: str(raw, "summary") ?? "",
                progress: str(raw, "progress") ?? "",
                source: str(raw, "source") ?? "Agent",
                model: str(raw, "model") ?? "",
                host: host,
                pid: pid,
                filePath: str(raw, "file_path") ?? str(t, "file_path"),
                cwd: cwd,
                terminalHandle: str(t, "terminal_handle"),
                paneKey: str(t, "pane_key"),
                worktreeId: str(t, "worktree_id"),
                environment: str(t, "environment"),
                updatedAt: num(raw, "updated_at") ?? now,
                expiresAt: expires,
                updatedAtReported: num(raw, "updated_at") != nil
            ))
        }
        return out.sorted { $0.updatedAt > $1.updatedAt }
    }

    static func parseAgentProjects(
        data: Data?,
        now: TimeInterval,
        hostOverride: TaskHost? = nil,
        checkLocalPID: Bool = true,
        isPIDAlive: (Int) -> Bool = { pid in pid > 0 && (kill(pid_t(pid), 0) == 0 || errno == EPERM) }
    ) -> [AgentProjectSummary] {
        guard let data,
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let rawItems = root["items"] as? [[String: Any]] else { return [] }
        func str(_ d: [String: Any], _ k: String) -> String? {
            if let s = d[k] as? String { return s.isEmpty ? nil : s }
            return nil
        }
        func num(_ d: [String: Any], _ k: String) -> TimeInterval? {
            guard let n = d[k] as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID(), n.doubleValue.isFinite else { return nil }
            return n.doubleValue
        }
        var out: [AgentProjectSummary] = []
        var seen = Set<String>()
        for raw in rawItems {
            guard let id = str(raw, "id"), !seen.contains(id) else { continue }
            let expires = num(raw, "expires_at")
            if let expires, expires <= now { continue }
            let hostStr = (str(raw, "host") ?? "mac").lowercased()
            let parsedHost: TaskHost = hostStr == "wsl" ? .wsl : (hostStr == "remote" ? .remote : .mac)
            let host: TaskHost = hostOverride ?? parsedHost
            let pid = (raw["pid"] as? NSNumber).flatMap { CFGetTypeID($0) != CFBooleanGetTypeID() ? $0.intValue : nil }
            if checkLocalPID, host == .mac, let pid, pid > 0, !isPIDAlive(pid) { continue }
            seen.insert(id)
            let stKind = (str(raw, "status") ?? "active").lowercased()
            let mappedStatus: TaskStatus = {
                switch stKind {
                case "blocked": return .blocked
                case "waiting", "paused", "idle": return .waiting
                default: return .running
                }
            }()
            let t = raw["target"] as? [String: Any] ?? [:]
            let cwd = str(raw, "cwd") ?? str(t, "cwd")
            let rawProject = str(raw, "project") ?? id
            out.append(AgentProjectSummary(
                id: id,
                project: Self.canonicalProjectName(rawProject, cwd: checkLocalPID ? cwd : nil),
                status: mappedStatus,
                statusKind: stKind,
                doing: str(raw, "doing") ?? "",
                result: str(raw, "result") ?? "",
                blocker: str(raw, "blocker") ?? "",
                nextStep: str(raw, "next") ?? "",
                source: str(raw, "source") ?? "Agent",
                host: host,
                pid: pid,
                filePath: str(raw, "file_path") ?? str(t, "file_path"),
                cwd: cwd,
                terminalHandle: str(t, "terminal_handle"),
                paneKey: str(t, "pane_key"),
                worktreeId: str(t, "worktree_id"),
                environment: str(t, "environment"),
                updatedAt: num(raw, "updated_at") ?? now,
                expiresAt: expires,
                updatedAtReported: num(raw, "updated_at") != nil
            ))
        }
        return out.sorted { $0.updatedAt > $1.updatedAt }
    }

    static func parseBotAlertAcks(_ data: Data?) -> (ids: [String: TimeInterval], dedupKeys: [String: TimeInterval]) {
        guard let data,
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let items = root["items"] as? [[String: Any]] else { return ([:], [:]) }
        var ids: [String: TimeInterval] = [:]
        var keys: [String: TimeInterval] = [:]
        func time(_ v: Any?) -> TimeInterval? {
            guard let n = v as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID(), n.doubleValue.isFinite else { return nil }
            return n.doubleValue
        }
        for it in items {
            // `alert_created_at` = the version (created_at) of the alert the owner actually clicked; it, not the
            // later write time, is what the ack covers. Legacy entries without it fall back to `acked_at`.
            let at = time(it["alert_created_at"]) ?? time(it["acked_at"]) ?? 0
            if let id = it["id"] as? String, !id.isEmpty { ids[id] = max(ids[id] ?? 0, at) }
            if let k = it["dedup_key"] as? String, !k.isEmpty { keys[k] = max(keys[k] ?? 0, at) }
        }
        return (ids, keys)
    }

    /// Urgent bot alerts go above everything (the 「重要待看」 strip); normal ones after Orca's own items.
    static func withBotAlerts(_ snap: OrcaSnapshot, alerts: [OrcaPendingItem], now: TimeInterval) -> OrcaSnapshot {
        withBotAlertsAndStatuses(snap, alerts: alerts, statuses: [], now: now)
    }

    static func withBotAlertsAndStatuses(
        _ snap: OrcaSnapshot,
        alerts: [OrcaPendingItem],
        statuses: [AgentStatusItem],
        projectSummaries: [AgentProjectSummary] = [],
        now: TimeInterval
    ) -> OrcaSnapshot {
        let liveAlerts = alerts.filter { ($0.botAlert?.expiresAt ?? .infinity) > now }
        let liveStatuses = statuses.filter { ($0.expiresAt ?? .infinity) > now }
        let liveProjects = projectSummaries.filter { ($0.expiresAt ?? .infinity) > now }
        guard !liveAlerts.isEmpty || !liveStatuses.isEmpty || !liveProjects.isEmpty else { return snap }
        var out = snap
        if !liveAlerts.isEmpty {
            out.pending = liveAlerts.filter(\.isUrgentBotAlert) + snap.pending + liveAlerts.filter { !$0.isUrgentBotAlert }
        }
        if !liveStatuses.isEmpty {
            var mergedStatusesByID: [String: AgentStatusItem] = [:]
            for s in out.agentStatuses + liveStatuses {
                if let prev = mergedStatusesByID[s.id], prev.updatedAt >= s.updatedAt { continue }
                mergedStatusesByID[s.id] = s
            }
            out.agentStatuses = mergedStatusesByID.values.sorted { $0.updatedAt > $1.updatedAt }
            var activeTasks: [MonitoredTask] = []
            var recentDone: [MonitoredTask] = []
            let sortedStatuses = liveStatuses.sorted { $0.updatedAt > $1.updatedAt }
            var enrichedTaskIDs = Set<String>()
            var seenPidlessPanes = Set<String>()
            for st in sortedStatuses {
                let phase = st.progress.isEmpty ? st.summary : "\(st.summary) · \(st.progress)"
                let model = st.model.isEmpty ? st.source : st.model
                if st.state != .done {
                    let stKey = Self.canonicalProjectKey(st.project)
                    let stLane = st.lane.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                    let stStem = Self.jobStem(st.lane).lowercased()
                    let stPane = st.paneKey?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                    let stTerm = st.terminalHandle?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                    let pidlessTargetKey: String? = (st.pid == nil)
                        ? (!stPane.isEmpty ? "pane:\(stPane)" : (!stTerm.isEmpty ? "term:\(stTerm)" : nil))
                        : nil
                    if let idx = out.tasks.firstIndex(where: { t in
                        if t.id == "report:\(st.id)" { return true }
                        guard t.status == .running || t.status == .blocked else { return false }
                        if let spid = st.pid, let tpid = t.pid, spid == tpid { return true }
                        if st.pid == nil || t.pid == nil {
                            if !stPane.isEmpty, t.paneKey == stPane { return true }
                            if !stTerm.isEmpty, t.terminalHandle == stTerm { return true }
                        }
                        guard !stKey.isEmpty, Self.canonicalProjectKey(t.project) == stKey, !stLane.isEmpty else { return false }
                        let tTitle = t.title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                        return tTitle == stLane || (!stStem.isEmpty && Self.jobStem(t.title).lowercased() == stStem)
                    }) {
                        if enrichedTaskIDs.insert(out.tasks[idx].id).inserted {
                            let existingAt = out.tasks[idx].lastActivityAt ?? 0
                            let isFresh = st.updatedAtReported ? (st.updatedAt >= existingAt - 5) : (existingAt == 0)
                            if !phase.isEmpty { out.tasks[idx].phaseText = phase }
                            if isFresh && !st.project.isEmpty && !ProjectRegistry.isGenericProjectToken(st.project) && !Self.isResidentBotProject(st.project) {
                                out.tasks[idx].project = st.project
                            }
                            if isFresh, let stCwd = st.cwd, !stCwd.isEmpty {
                                out.tasks[idx].cwd = stCwd
                            }
                            out.tasks[idx].lastActivityAt = max(existingAt, st.updatedAt)
                            if out.tasks[idx].logPath == nil, let fp = st.filePath, !fp.isEmpty { out.tasks[idx].logPath = fp }
                            if out.tasks[idx].terminalHandle == nil, let th = st.terminalHandle, !th.isEmpty { out.tasks[idx].terminalHandle = th }
                            if out.tasks[idx].worktreeId == nil, let wid = st.worktreeId, !wid.isEmpty { out.tasks[idx].worktreeId = wid }
                            if out.tasks[idx].paneKey == nil, let pk = st.paneKey, !pk.isEmpty { out.tasks[idx].paneKey = pk }
                        }
                        if let key = pidlessTargetKey { seenPidlessPanes.insert(key) }
                        continue
                    }
                    if let key = pidlessTargetKey, !seenPidlessPanes.insert(key).inserted {
                        continue
                    }
                }
                let reportID = "report:\(st.id)"
                let mt = MonitoredTask(
                    id: reportID,
                    host: st.host,
                    hostLabel: st.host == .wsl ? "WSL" : "Mac",
                    source: .agentReport,
                    status: st.state,
                    project: st.project,
                    title: st.lane,
                    agentOrModel: model,
                    phaseText: phase,
                    logTail: "",
                    startedAt: nil,
                    lastActivityAt: st.updatedAt,
                    pid: st.pid,
                    rssMB: nil,
                    cwd: st.cwd,
                    logPath: st.filePath,
                    terminalHandle: st.terminalHandle,
                    worktreeId: st.worktreeId,
                    paneKey: st.paneKey,
                    environment: st.environment,
                    commandPreview: nil
                )
                if st.state == .done {
                    if !out.recentTasks.contains(where: { $0.id == reportID }) {
                        recentDone.append(mt)
                    }
                } else {
                    activeTasks.append(mt)
                }
            }
            out.tasks = activeTasks + out.tasks
            out.recentTasks = Array((recentDone + out.recentTasks).prefix(12))
        }
        if !liveProjects.isEmpty {
            var mergedByProjKey: [String: AgentProjectSummary] = [:]
            for p in out.agentProjects + liveProjects {
                let k = Self.canonicalProjectKey(p.project)
                let dedupKey = k.isEmpty ? p.id : k
                if let prev = mergedByProjKey[dedupKey], prev.updatedAt >= p.updatedAt { continue }
                mergedByProjKey[dedupKey] = p
            }
            out.agentProjects = mergedByProjKey.values.sorted { $0.updatedAt > $1.updatedAt }
        }
        out.collectors = Self.reconcileCollectorCounts(collectors: out.collectors, tasks: out.tasks)
        return out
    }

    private static func mtime(_ url: URL) -> TimeInterval {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              let date = attrs[.modificationDate] as? Date else { return 0 }
        return date.timeIntervalSince1970
    }

    /// Cheap stat of both files on every publish; re-parse only when either mtime moved (or `force`).
    fileprivate func currentBotAlerts(now: TimeInterval, force: Bool = false) -> [OrcaPendingItem] {
        let am = Self.mtime(Self.botAlertsURL)
        let km = Self.mtime(Self.botAlertsAckURL)
        stateLock.lock()
        let stale = force || am != botAlertsMtime || km != botAlertsAckMtime
        let cached = botAlertItems
        botAlertsParseSeq &+= stale ? 1 : 0
        let mySeq = botAlertsParseSeq
        stateLock.unlock()
        guard stale else { return cached }
        let parsed = Self.parseBotAlerts(
            alertsData: try? Data(contentsOf: Self.botAlertsURL),
            ackData: try? Data(contentsOf: Self.botAlertsAckURL),
            now: now
        )
        stateLock.lock()
        defer { stateLock.unlock() }
        // A parse that started after ours already stored a newer view (e.g. right after an ack): keep it.
        guard mySeq > botAlertsAppliedParseSeq else { return botAlertItems }
        botAlertsAppliedParseSeq = mySeq
        botAlertItems = parsed
        botAlertsMtime = am
        botAlertsAckMtime = km
        return parsed
    }

    fileprivate func currentAgentStatuses(now: TimeInterval, force: Bool = false) -> [AgentStatusItem] {
        let sm = Self.mtime(Self.botStatusURL)
        stateLock.lock()
        let stale = force || sm != agentStatusMtime
        let cached = agentStatusItems
        agentStatusParseSeq &+= stale ? 1 : 0
        let mySeq = agentStatusParseSeq
        stateLock.unlock()
        guard stale else { return cached }
        let parsed = Self.parseAgentStatuses(data: try? Data(contentsOf: Self.botStatusURL), now: now)
        stateLock.lock()
        defer { stateLock.unlock() }
        guard mySeq > agentStatusAppliedParseSeq else { return agentStatusItems }
        agentStatusAppliedParseSeq = mySeq
        agentStatusItems = parsed
        agentStatusMtime = sm
        return parsed
    }

    fileprivate func currentAgentProjects(now: TimeInterval, force: Bool = false) -> [AgentProjectSummary] {
        let pm = Self.mtime(Self.botProjectsURL)
        stateLock.lock()
        let stale = force || pm != agentProjectMtime
        let cached = agentProjectItems
        agentProjectParseSeq &+= stale ? 1 : 0
        let mySeq = agentProjectParseSeq
        stateLock.unlock()
        guard stale else { return cached }
        let parsed = Self.parseAgentProjects(data: try? Data(contentsOf: Self.botProjectsURL), now: now)
        stateLock.lock()
        defer { stateLock.unlock() }
        guard mySeq > agentProjectAppliedParseSeq else { return agentProjectItems }
        agentProjectAppliedParseSeq = mySeq
        agentProjectItems = parsed
        agentProjectMtime = pm
        return parsed
    }

    /// Distributed-notification path: re-read hud-alerts.json, hud-status.json & hud-projects.json now and republish without waiting for the next poll.
    func reloadBotAlertsNow() {
        queue.async { [weak self] in
            guard let self else { return }
            let now = Date().timeIntervalSince1970
            _ = self.currentBotAlerts(now: now, force: true)
            _ = self.currentAgentStatuses(now: now, force: true)
            _ = self.currentAgentProjects(now: now, force: true)
            self.publishMergedSnapshotForAlerts()
        }
    }

    /// One ack-file entry, bound to the clicked alert version (`alert_created_at`), never to the write time: a
    /// resend with a fresh id / newer created_at that lands before this write is still shown and still deduped.
    static func botAlertAckEntry(rawID: String, dedupKey: String, alertCreatedAt: TimeInterval, ackedAt: TimeInterval) -> [String: Any] {
        ["id": rawID, "dedup_key": dedupKey, "alert_created_at": alertCreatedAt, "acked_at": ackedAt, "by": "vibedeck"]
    }

    /// 「已读」: append to hud-alerts-ack.json (atomic replace) so both bots see the owner has read it.
    func ackBotAlert(_ item: OrcaPendingItem) {
        guard item.kind == .botAlert else { return }
        stateLock.lock()
        let ackedAt = Date().timeIntervalSince1970
        locallyAckedBotIDs[item.id] = ackedAt
        if locallyAckedBotIDs.count > 500 {  // ids are unique per send; drop the oldest day+ entries
            locallyAckedBotIDs = locallyAckedBotIDs.filter { ackedAt - $0.value < 86400 }
        }
        let barrier = bumpPublishBarrierLocked()
        stateLock.unlock()
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.appliedPublishSeq = max(self.appliedPublishSeq, barrier)
            var updated = self.snapshot
            updated.pending.removeAll { $0.id == item.id }
            self.snapshot = updated
        }
        ackBotAlertsBatch([item])
    }

    private func ackBotAlertsBatch(_ batch: [OrcaPendingItem]) {
        ackQueue.async { [weak self] in
            guard let self else { return }
            let now = Date().timeIntervalSince1970
            let url = Self.botAlertsAckURL
            var root = (try? Data(contentsOf: url)).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
            var items = (root["items"] as? [[String: Any]]) ?? []
            for item in batch where item.kind == .botAlert {
                let rawID = item.id.hasPrefix("bot:") ? String(item.id.dropFirst(4)) : item.id
                let dedup = item.botAlert?.dedupKey ?? rawID
                let version = item.botAlert?.createdAt ?? item.updatedAt
                items.removeAll { ($0["id"] as? String) == rawID }
                items.append(Self.botAlertAckEntry(rawID: rawID, dedupKey: dedup, alertCreatedAt: version, ackedAt: now))
            }
            if items.count > 200 { items = Array(items.suffix(200)) }
            root["version"] = 1
            root["updated_at"] = now
            root["items"] = items
            do {
                try FileManager.default.createDirectory(at: Self.botSharedDirectory, withIntermediateDirectories: true)
                let data = try JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys])
                try data.write(to: url, options: .atomic)
            } catch {
                orcaLog.error("bot alert ack write failed: \(error.localizedDescription, privacy: .public)")
            }
            self.queue.async { [weak self] in
                guard let self else { return }
                _ = self.currentBotAlerts(now: Date().timeIntervalSince1970, force: true)
                self.publishMergedSnapshotForAlerts()
            }
        }
    }

    /// Click on a bot alert: orca_url → terminal/pane/worktree → source app bundle → file → bring Orca forward.
    @discardableResult
    func focusBotAlert(_ item: OrcaPendingItem) -> String? {
        let t = item.botAlert?.target ?? BotAlertTarget()
        if let raw = t.orcaURL, let url = URL(string: raw), url.scheme != nil {
            NSWorkspace.shared.open(url)
            return nil
        }
        let hasTerminal = !(t.terminalHandle ?? "").isEmpty
        let hasPane = !(t.paneKey ?? "").isEmpty
        let hasWorktree = !(t.worktreeId ?? "").isEmpty
        if hasTerminal || hasPane || hasWorktree {
            focusWorktreeFromAlert(worktreeId: t.worktreeId, paneKey: t.paneKey, terminalHandle: t.terminalHandle, environment: t.environment)
            return nil
        }
        if let bundle = t.appBundleId, !bundle.isEmpty, bundle != "com.stablyai.orca" {
            if let running = NSRunningApplication.runningApplications(withBundleIdentifier: bundle).first {
                running.activate()
                return nil
            }
            if let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundle) {
                NSWorkspace.shared.openApplication(at: appURL, configuration: NSWorkspace.OpenConfiguration()) { _, _ in }
                return nil
            }
        }
        if let file = item.botAlert?.filePath ?? t.filePath, openFilePath(file) {
            return nil
        }
        let appURL = URL(fileURLWithPath: "/Applications/Orca.app")
        if FileManager.default.fileExists(atPath: appURL.path) {
            NSWorkspace.shared.openApplication(at: appURL, configuration: NSWorkspace.OpenConfiguration()) { _, _ in }
        }
        var hint: [String] = [item.botAlert?.project ?? item.botAlert?.sourceLabel ?? "agent"]
        if let bot = t.bot { hint.append(bot) }
        if let n = t.itemId { hint.append("#\(n)") }
        if let chat = t.chatId { hint.append(L("会话 ", "chat ") + chat) }
        return L("已切到 Orca：", "Opened Orca: ") + hint.joined(separator: " · ")
    }
}
