import Cocoa
import Combine
import Foundation
import SwiftUI

// MARK: - Model (decoded from Resources/vibedeck-mainline.py)

/// Decodes `T` but turns a malformed element into nil instead of failing the whole payload.
struct MBLossy<T: Decodable>: Decodable {
    let value: T?
    init(from decoder: Decoder) throws { value = try? T(from: decoder) }
}

struct MBCount: Decodable, Equatable, Hashable {
    var name: String
    var count: Int
}

struct MBBoard: Decodable, Equatable {
    var goal: String?
    var now: String?
    var result: String?
    var next: String?
    var blocker: String?
    var owner: String?
    var status: String?
    var progress: String?
    var statusKind: String?
    var progressAt: Double?
}

struct MBRound: Decodable, Equatable {
    var round: Int?
    var end: Double?
    var status: String?
}

struct MBShell: Decodable, Equatable {
    var name: String
    var board: MBBoard?
    var boardMissing: Bool?
    var fallbackNext: String?
    var fallbackWaiting: String?
    var pendingCount: Int?
    var pendingItems: [String]?
    var pendingSince: Double?
    var costTodayUsd: Double?
    var roundsToday: Int?
    var latestRound: MBRound?
    var lastCommitAt: Double?
    var lastCommitRound: Int?
    var roundsWithoutCommit: Int?
    var shellAlive: Bool?
    var updatedText: String?
    var statePath: String?
}

struct MBProc: Decodable, Equatable, Identifiable {
    var pid: Int
    var name: String?
    var cmd: String?
    var cpuPct: Double?
    var rssMb: Double?
    var startedAt: Double?
    var id: Int { pid }
}

struct MBWSLLane: Decodable, Equatable {
    var path: String?
    var name: String?
    var procCount: Int?
    var cpuPct: Double?
    var rssMb: Double?
    var startedAt: Double?
    var kinds: [MBCount]?
    var procs: [MBProc]?
}

struct MBSwarmMember: Decodable, Equatable {
    var name: String?
    var model: String?
    var provider: String?
}

struct MBSwarm: Decodable, Equatable {
    var dir: String?
    var members: [MBSwarmMember]?
    var status: String?
    var goal: String?
    var reason: String?
}

struct MBAgent: Decodable, Equatable {
    var type: String?
    var state: String?
    var title: String?
    var prompt: String?
    var lastMessage: String?
}

struct MBWorker: Decodable, Equatable {
    var dispatch: String?
    var task: String?
    var agent: String?
    var state: String?
    var liveness: String?
}

struct MBLaneDetail: Decodable, Equatable {
    var path: String?
    var branch: String?
    var comment: String?
    var worktreeId: String?
    var workspaceStatus: String?
    var agents: [MBAgent]?
    var workers: [MBWorker]?
    var preview: String?
    var environment: String?
    var tag: String?
    var note: String?
    var cmd: String?
    var cwd: String?
    var log: String?
    var artifacts: [String]?
    var swarm: MBSwarm?
    var wslLane: MBWSLLane?
}

struct MBLane: Decodable, Equatable, Identifiable {
    var id: String
    var kind: String
    var host: String
    var name: String
    var subtitle: String?
    var agents: [String]
    var doing: String?
    var startedAt: Double?
    var lastActivityAt: Double?
    var status: String
    var statusText: String?
    var detail: MBLossy<MBLaneDetail>?

    var info: MBLaneDetail? { detail?.value }

    static func == (a: MBLane, b: MBLane) -> Bool {
        a.id == b.id && a.status == b.status && a.doing == b.doing && a.agents == b.agents && a.name == b.name
            && a.lastActivityAt == b.lastActivityAt && a.info == b.info
    }

    var kindLabel: String {
        switch kind {
        case "worktree": return L("工作区", "Worktree")
        case "shell": return L("轮次外壳", "Round shell")
        case "job": return L("后台作业", "Background job")
        case "swarm": return L("蜂群", "Swarm")
        case "wsl": return L("WSL 工作目录", "WSL work dir")
        case "sched": return L("调度器任务", "Scheduler run")
        case "arr": return L("ARR-HQ 自动科研", "ARR-HQ research step")
        default: return kind
        }
    }
}

struct MBProject: Decodable, Equatable, Identifiable {
    var key: String
    var name: String
    var statusKind: String
    var worktreeCount: Int
    var laneCount: Int
    var activeAgents: Int
    var modelMix: [MBCount]
    var counts: [String: Int]
    var lanes: [MBLossy<MBLane>]
    var shell: MBShell?
    var id: String { key }

    var laneList: [MBLane] { lanes.compactMap(\.value) }
    var hasActivity: Bool { shell != nil || laneList.contains { $0.status != "idle" } }

    static func == (a: MBProject, b: MBProject) -> Bool {
        a.key == b.key && a.statusKind == b.statusKind && a.worktreeCount == b.worktreeCount && a.activeAgents == b.activeAgents
            && a.modelMix == b.modelMix && a.counts == b.counts && a.shell == b.shell && a.laneList == b.laneList
    }
}

struct MBQQ: Decodable, Equatable {
    var present: Bool?
    var alive: Bool?
    var outboxCount: Int?
    var outboxStuck: Int?
    var outboxOldestAgeS: Double?
    var lastInboundAt: Double?
}

/// ARR-HQ (automatic research loop on WSL), as summarised by the WSL collector.
struct MBArr: Decodable, Equatable {
    var present: Bool?
    var fresh: Bool?
    var hubAlive: Bool?
    var stateAgeS: Int?
    var budgetText: String?
    var activeGoals: [String]?
    var activeRuns: Int?
    var warnings: [String]?
}

struct MBRoot: Decodable, Equatable {
    var generatedAt: Double
    var toolsPresent: Bool?
    var board: [MBLossy<MBProject>]
    var qq: MBQQ?
    var arrHq: MBLossy<MBArr>?

    var projects: [MBProject] { board.compactMap(\.value) }
    var arr: MBArr? { arrHq?.value }

    static func == (a: MBRoot, b: MBRoot) -> Bool { a.projects == b.projects && a.qq == b.qq && a.arr == b.arr }
}

struct MBLaneExtra: Decodable, Equatable {
    struct Artifact: Decodable, Equatable { var path: String; var mtime: Double? }
    var logTail: String?
    var commits: [String]?
    var branch: String?
    var artifacts: [Artifact]?
    var boardTail: String?
}

// MARK: - Monitor

/// Runs the mainline helper with the data OrcaMonitor already fetched (no extra Orca CLI calls).
/// Every 30 s while the board is on screen, every 120 s otherwise.
final class MainlineMonitor: ObservableObject {
    static let shared = MainlineMonitor()

    @Published private(set) var root: MBRoot?
    @Published private(set) var lastError: String?
    @Published private(set) var extras: [String: MBLaneExtra] = [:]
    @Published private(set) var loadingDetail: Set<String> = []

    private let queue = DispatchQueue(label: "io.github.xixilys.vibedeck.mainline", qos: .utility)
    private var timer: DispatchSourceTimer?
    private var visibleCount = 0
    private let visibleLock = NSLock()
    private var visibleFlag = false
    /// Whether a board view is on screen; OrcaMonitor polls Orca half as often when nobody is looking.
    var isVisible: Bool {
        visibleLock.lock(); defer { visibleLock.unlock() }
        return visibleFlag
    }
    private var running = false
    private var lastRunAt: TimeInterval = 0

    static func scriptPath() -> String? {
        if let url = Bundle.main.url(forResource: "vibedeck-mainline", withExtension: "py") { return url.path }
        let dev = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Resources/vibedeck-mainline.py").path
        return FileManager.default.fileExists(atPath: dev) ? dev : nil
    }

    func start() {
        queue.async { [weak self] in
            guard let self, self.timer == nil else { return }
            self.schedule(after: 3)
        }
    }

    /// Board views call this on appear/disappear so polling is fast only while someone looks at it.
    func setVisible(_ visible: Bool) {
        queue.async { [weak self] in
            guard let self else { return }
            self.visibleCount = max(0, self.visibleCount + (visible ? 1 : -1))
            self.visibleLock.lock()
            self.visibleFlag = self.visibleCount > 0
            self.visibleLock.unlock()
            if visible, Date().timeIntervalSince1970 - self.lastRunAt > 10 {
                // Orca was polled slowly while hidden: refresh it, then rebuild the board once that data is in.
                OrcaMonitor.shared.refreshNow(includeRemote: false)
                self.schedule(after: 1.5)
            } else if self.timer == nil {
                self.schedule(after: self.interval)
            }
        }
    }

    func refreshNow() {
        queue.async { [weak self] in self?.schedule(after: 0) }
    }

    private var interval: TimeInterval { visibleCount > 0 ? 30 : 120 }

    private func schedule(after delay: TimeInterval) {
        timer?.cancel()
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now() + delay)
        t.setEventHandler { [weak self] in
            guard let self else { return }
            self.runOnce()
            self.schedule(after: self.interval)
        }
        timer = t
        t.resume()
    }

    private func runOnce() {
        guard !running, let script = Self.scriptPath() else { return }
        running = true
        defer { running = false; lastRunAt = Date().timeIntervalSince1970 }
        let input = OrcaMonitor.shared.boardInputsJSON()
        let (out, err) = Self.runPython(script: script, args: ["--stdin"], stdin: input, timeout: 15)
        guard let out, !out.isEmpty else {
            let msg = err ?? L("看板采集没有输出", "Board helper returned nothing")
            DispatchQueue.main.async { self.lastError = msg }
            return
        }
        do {
            let decoded = try Self.decodeRoot(out)
            DispatchQueue.main.async {
                if self.root != decoded { self.root = decoded }
                self.lastError = nil
            }
        } catch {
            DispatchQueue.main.async { self.lastError = L("看板数据解析失败：", "Board decode failed: ") + "\(error)" }
        }
    }

    static func decodeRoot(_ data: Data) throws -> MBRoot {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try decoder.decode(MBRoot.self, from: data)
    }

    /// Used by `--debug-board --render` to draw a board without the polling loop.
    func inject(_ root: MBRoot) { self.root = root }

    func loadDetail(for lane: MBLane) {
        let info = lane.info
        var ref: [String: Any] = ["host": lane.host]
        if let log = info?.log, !log.isEmpty { ref["log"] = log }
        if let p = info?.path ?? info?.wslLane?.path ?? info?.cwd, !p.isEmpty, lane.kind != "job" { ref["path"] = p }
        if lane.kind == "job" || lane.kind == "swarm", let cwd = info?.cwd { ref["cwd"] = cwd }
        if let arts = info?.artifacts { ref["artifacts"] = arts }
        if let dir = info?.swarm?.dir, !dir.isEmpty { ref["swarm_dir"] = dir }
        if let d = info?.workers?.first?.dispatch { ref["dispatch"] = d }
        let laneID = lane.id
        DispatchQueue.main.async { self.loadingDetail.insert(laneID) }
        queue.async {
            guard let script = Self.scriptPath(), let data = try? JSONSerialization.data(withJSONObject: ref) else { return }
            let (out, _) = Self.runPython(script: script, args: ["--detail"], stdin: data, timeout: 15)
            let decoder = JSONDecoder()
            decoder.keyDecodingStrategy = .convertFromSnakeCase
            let extra = out.flatMap { try? decoder.decode(MBLaneExtra.self, from: $0) }
            DispatchQueue.main.async {
                self.loadingDetail.remove(laneID)
                if let extra { self.extras[laneID] = extra }
            }
        }
    }

    /// Runs /usr/bin/python3 -I <script> with stdin; reads stdout concurrently so a large payload cannot fill the pipe.
    static func runPython(script: String, args: [String], stdin: Data, timeout: TimeInterval) -> (Data?, String?) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        process.arguments = ["-I", script] + args
        let inPipe = Pipe(), outPipe = Pipe(), errPipe = Pipe()
        process.standardInput = inPipe
        process.standardOutput = outPipe
        process.standardError = errPipe
        do { try process.run() } catch { return (nil, "\(error)") }
        final class Box { var out = Data(); var err = Data() }
        let box = Box()
        let group = DispatchGroup()
        group.enter()
        DispatchQueue.global(qos: .utility).async {
            box.out = outPipe.fileHandleForReading.readDataToEndOfFile()
            group.leave()
        }
        group.enter()
        DispatchQueue.global(qos: .utility).async {
            box.err = errPipe.fileHandleForReading.readDataToEndOfFile()
            group.leave()
        }
        inPipe.fileHandleForWriting.write(stdin)
        try? inPipe.fileHandleForWriting.close()
        if group.wait(timeout: .now() + timeout) == .timedOut {
            process.terminate()
            return (nil, L("看板采集超时", "Board helper timed out"))
        }
        process.waitUntilExit()
        let errText = String(data: box.err, encoding: .utf8).flatMap { $0.isEmpty ? nil : String($0.suffix(300)) }
        return (process.terminationStatus == 0 ? box.out : nil, errText)
    }
}

// MARK: - Formatting

enum MBFormat {
    static func elapsed(_ seconds: Double) -> String {
        let s = max(0, Int(seconds))
        if s < 60 { return L("\(s) 秒", "\(s)s") }
        let m = s / 60
        if m < 60 { return L("\(m) 分钟", "\(m) min") }
        let h = m / 60
        if h < 48 { return L("\(h) 小时 \(m % 60) 分", "\(h)h \(m % 60)m") }
        return L("\(h / 24) 天 \(h % 24) 小时", "\(h / 24)d \(h % 24)h")
    }

    static func ago(_ ts: Double?, now: Double) -> String {
        guard let ts, ts > 0 else { return L("未知", "unknown") }
        return elapsed(now - ts) + L("前", " ago")
    }

    static func clock(_ ts: Double?, now: Double) -> String {
        guard let ts, ts > 0 else { return "—" }
        let date = Date(timeIntervalSince1970: ts)
        let f = DateFormatter()
        f.dateFormat = Calendar.current.isDate(date, inSameDayAs: Date(timeIntervalSince1970: now)) ? "HH:mm" : "M月d日 HH:mm"
        return f.string(from: date)
    }

    static func projectStatus(_ kind: String) -> (String, Color) {
        switch kind {
        case "active": return (L("推进中", "Moving"), Color(red: 0.32, green: 0.86, blue: 0.52))
        case "waiting": return (L("等结果", "Waiting on results"), Color(red: 0.42, green: 0.70, blue: 1.0))
        case "blocked": return (L("卡住", "Blocked"), Color(red: 1.0, green: 0.42, blue: 0.38))
        case "owner": return (L("等主人", "Needs owner"), Color(red: 1.0, green: 0.66, blue: 0.22))
        default: return (L("空闲", "Idle"), Color(white: 0.62))
        }
    }

    static func laneColor(_ status: String) -> Color {
        switch status {
        case "running": return Color(red: 0.32, green: 0.86, blue: 0.52)
        case "waiting": return Color(red: 0.42, green: 0.70, blue: 1.0)
        case "review": return Color(red: 0.78, green: 0.62, blue: 1.0)
        case "failed": return Color(red: 1.0, green: 0.42, blue: 0.38)
        default: return Color(white: 0.62)
        }
    }

    /// >3 h yellow, >8 h red, as the owner asked for "最后实质进展".
    static func ageColor(_ ts: Double?, now: Double, warn: Double = 3 * 3600, bad: Double = 8 * 3600) -> Color {
        guard let ts else { return Color(white: 0.75) }
        let age = now - ts
        if age > bad { return Color(red: 1.0, green: 0.45, blue: 0.40) }
        if age > warn { return Color(red: 1.0, green: 0.82, blue: 0.30) }
        return Color(white: 0.88)
    }
}

// MARK: - Views

private enum MBStyle {
    static let ink = Color(white: 0.96)
    static let ink2 = Color(white: 0.80)
    static let ink3 = Color(white: 0.66)
    static let card = Color(red: 0.11, green: 0.115, blue: 0.14)
    static let card2 = Color(red: 0.15, green: 0.155, blue: 0.185)
    static let line = Color.white.opacity(0.10)
}

/// Three levels: project cards -> parallel lanes -> one lane's full information.
struct MainlineBoardView: View {
    @ObservedObject var monitor = MainlineMonitor.shared
    var large: Bool = false
    /// Offline rendering: open every active project card (ImageRenderer has no clicks).
    var expandAll: Bool = false
    var openLanes: Set<String> = []
    @State private var expandedProjects: Set<String> = []
    @State private var expandedLanes: Set<String> = []
    @State private var showIdleProjects = false
    @State private var showIdleLanes: Set<String> = []

    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { ctx in
            let now = ctx.date.timeIntervalSince1970
            VStack(alignment: .leading, spacing: 8) {
                summaryBar(now: now)
                if let err = monitor.lastError {
                    Text(err).font(.system(size: 11)).foregroundStyle(Color(red: 1.0, green: 0.75, blue: 0.45)).lineLimit(2)
                }
                if let root = monitor.root {
                    let active = root.projects.filter(\.hasActivity)
                    let idle = root.projects.filter { !$0.hasActivity }
                    ForEach(active) { p in projectCard(p, now: now) }
                    if !idle.isEmpty {
                        Button {
                            showIdleProjects.toggle()
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: showIdleProjects ? "chevron.down" : "chevron.right")
                                Text(L("另有 \(idle.count) 个项目没有在跑的车道（\(idle.reduce(0) { $0 + $1.worktreeCount }) 个空闲工作区）",
                                       "\(idle.count) more projects with nothing running (\(idle.reduce(0) { $0 + $1.worktreeCount }) idle worktrees)"))
                                Spacer()
                            }
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(MBStyle.ink2)
                            .padding(.horizontal, 10).padding(.vertical, 7)
                            .background(RoundedRectangle(cornerRadius: 9).fill(MBStyle.card))
                        }
                        .buttonStyle(.plain)
                        if showIdleProjects {
                            ForEach(idle) { p in projectCard(p, now: now) }
                        }
                    }
                } else {
                    Text(L("正在读取各项目的主线和并行车道…", "Reading projects and lanes…"))
                        .font(.system(size: 12)).foregroundStyle(MBStyle.ink2).padding(.vertical, 12)
                }
            }
        }
        .onAppear { monitor.setVisible(true) }
        .onDisappear { monitor.setVisible(false) }
    }

    // Top line: totals + QQ bridge + refresh + big window
    private func summaryBar(now: Double) -> some View {
        let projects = monitor.root?.projects ?? []
        let running = projects.reduce(0) { $0 + ($1.counts["running"] ?? 0) }
        let agents = projects.reduce(0) { $0 + $1.activeAgents }
        let cost = projects.compactMap { $0.shell?.costTodayUsd }.reduce(0, +)
        return HStack(spacing: 8) {
            Text(L("跑着的车道 \(running) · 在干活的 agent \(agents)", "\(running) lanes running · \(agents) agents working"))
                .font(.system(size: 12, weight: .semibold)).foregroundStyle(MBStyle.ink)
            if cost > 0 {
                Text(L(String(format: "外壳今日花费 $%.2f（官方价）", cost), String(format: "Shells today $%.2f (list price)", cost)))
                    .font(.system(size: 11)).foregroundStyle(MBStyle.ink2)
                    .help(L("三个 agy 轮次外壳今天每一轮的 Gemini 用量，按 Google 官方 API 价换算的美元；不含后台作业里另起的模型。",
                            "Gemini usage of the agy round shells today at Google's official API prices; background jobs' own models are not included."))
            }
            qqChip(now: now)
            arrChip()
            Spacer(minLength: 4)
            Button { monitor.refreshNow(); OrcaMonitor.shared.refreshNow(includeRemote: true) } label: {
                Label(L("刷新", "Refresh"), systemImage: "arrow.clockwise")
            }
            .buttonStyle(.plain).font(.system(size: 11, weight: .semibold)).foregroundStyle(MBStyle.ink2)
            if !large {
                Button { MainlineWindowController.shared.show() } label: {
                    Label(L("大窗口", "Open window"), systemImage: "macwindow")
                }
                .buttonStyle(.plain).font(.system(size: 11, weight: .semibold)).foregroundStyle(MBStyle.ink2)
            }
        }
    }

    @ViewBuilder
    private func qqChip(now: Double) -> some View {
        if let qq = monitor.root?.qq, qq.present == true {
            let stuck = qq.outboxStuck ?? 0
            let (text, color): (String, Color) = {
                if qq.alive != true { return (L("QQ 桥没在运行", "QQ bridge down"), Color(red: 1.0, green: 0.45, blue: 0.40)) }
                if stuck > 0 {
                    let age = MBFormat.elapsed(qq.outboxOldestAgeS ?? 0)
                    return (L("QQ 桥有 \(stuck) 条消息没发出去（最久 \(age)）", "QQ bridge: \(stuck) unsent (oldest \(age))"), Color(red: 1.0, green: 0.82, blue: 0.30))
                }
                return (L("QQ 桥正常", "QQ bridge OK"), Color(red: 0.32, green: 0.86, blue: 0.52))
            }()
            HStack(spacing: 4) {
                Circle().fill(color).frame(width: 7, height: 7)
                Text(text).font(.system(size: 11)).foregroundStyle(MBStyle.ink2)
            }
            .help(qq.lastInboundAt.map { L("最近一次收到 QQ 消息：", "Last QQ message received: ") + MBFormat.ago($0, now: now) } ?? "")
        }
    }

    @ViewBuilder
    private func arrChip() -> some View {
        if let a = monitor.root?.arr, a.present == true {
            let goals = a.activeGoals?.count ?? 0
            let runs = a.activeRuns ?? 0
            let problems = (a.warnings ?? []).filter { !$0.contains("没更新") && !$0.contains("没在运行") }
            let (text, color): (String, Color) = {
                if a.fresh != true {
                    return (L("ARR-HQ 状态 \(MBFormat.elapsed(Double(a.stateAgeS ?? 0))) 没更新", "ARR-HQ stale for \(MBFormat.elapsed(Double(a.stateAgeS ?? 0)))"), Color(red: 1.0, green: 0.45, blue: 0.40))
                }
                if a.hubAlive != true { return (L("ARR-HQ 控制器没在运行", "ARR-HQ controller down"), Color(red: 1.0, green: 0.45, blue: 0.40)) }
                let base = L("ARR-HQ 自动科研：\(goals) 个目标、\(runs) 步在跑", "ARR-HQ: \(goals) goals, \(runs) steps running")
                if !problems.isEmpty { return (base + L(" · \(problems.count) 个问题", " · \(problems.count) issues"), Color(red: 1.0, green: 0.82, blue: 0.30)) }
                return (base, Color(red: 0.32, green: 0.86, blue: 0.52))
            }()
            HStack(spacing: 4) {
                Circle().fill(color).frame(width: 7, height: 7)
                Text(text).font(.system(size: 11)).foregroundStyle(MBStyle.ink2)
            }
            .help(([a.budgetText].compactMap { $0 } + (a.activeGoals ?? []).map { L("在跑的目标：", "Goal: ") + $0 } + (a.warnings ?? []))
                .joined(separator: "\n"))
        }
    }

    // MARK: Level 1 — project card

    private func projectCard(_ p: MBProject, now: Double) -> some View {
        let expanded = (expandAll && p.hasActivity) || expandedProjects.contains(p.key)
        let (statusText, statusColor) = MBFormat.projectStatus(p.statusKind)
        let board = p.shell?.board
        return VStack(alignment: .leading, spacing: 6) {
            Button {
                if expanded { expandedProjects.remove(p.key) } else { expandedProjects.insert(p.key) }
            } label: {
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 8) {
                        Image(systemName: expanded ? "chevron.down" : "chevron.right")
                            .font(.system(size: 10, weight: .bold)).foregroundStyle(MBStyle.ink3)
                        Circle().fill(statusColor).frame(width: 9, height: 9)
                        Text(p.name).font(.system(size: 14, weight: .bold)).foregroundStyle(MBStyle.ink)
                        Text(statusText).font(.system(size: 11, weight: .semibold))
                            .padding(.horizontal, 7).padding(.vertical, 2)
                            .background(Capsule().fill(statusColor.opacity(0.22)))
                            .foregroundStyle(statusColor)
                        Spacer(minLength: 4)
                        Text(headerCounts(p)).font(.system(size: 11)).foregroundStyle(MBStyle.ink2).lineLimit(1)
                    }
                    if let line = nowLine(p) {
                        Text(line.text)
                            .font(.system(size: 12))
                            .foregroundStyle(line.stale ? Color(red: 1.0, green: 0.82, blue: 0.30) : MBStyle.ink)
                            .fixedSize(horizontal: false, vertical: true)
                            .multilineTextAlignment(.leading)
                    }
                    if let shell = p.shell {
                        shellFacts(shell, board: board, now: now)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if expanded {
                if let shell = p.shell { boardFields(shell) }
                lanesList(p, now: now)
            }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(MBStyle.card))
        .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).strokeBorder(statusColor.opacity(0.35), lineWidth: 0.8))
    }

    private func headerCounts(_ p: MBProject) -> String {
        let mix = p.modelMix.map { "\($0.name)×\($0.count)" }.joined(separator: "、")
        var zh = "工作区 \(p.worktreeCount) · 车道 \(p.laneCount) · 在干活的 agent \(p.activeAgents)"
        var en = "\(p.worktreeCount) worktrees · \(p.laneCount) lanes · \(p.activeAgents) agents working"
        if !mix.isEmpty { zh += "（\(mix)）"; en += " (\(mix))" }
        return L(zh, en)
    }

    private func nowLine(_ p: MBProject) -> (text: String, stale: Bool)? {
        guard let shell = p.shell else { return nil }
        if let now = shell.board?.now, !now.isEmpty {
            return (L("现在在推：", "Now: ") + now, false)
        }
        if let next = shell.fallbackNext, !next.isEmpty {
            return (L("下一步：", "Next: ") + next + L("（主线看板还没更新）", " (board not written yet)"), true)
        }
        return nil
    }

    private func shellFacts(_ s: MBShell, board: MBBoard?, now: Double) -> some View {
        HStack(spacing: 10) {
            if let at = board?.progressAt {
                Text(L("最后实质进展 ", "Last real progress ") + MBFormat.ago(at, now: now))
                    .foregroundStyle(MBFormat.ageColor(at, now: now))
                    .help(board?.progress ?? "")
            }
            if let n = s.pendingCount, n > 0 {
                Text(L("待主人拍板 \(n) 条", "\(n) decisions for owner") + (s.pendingSince.map { L("（已等 ", " (waiting ") + MBFormat.elapsed(now - $0) + L("）", ")") } ?? ""))
                    .foregroundStyle(Color(red: 1.0, green: 0.70, blue: 0.30))
                    .help((s.pendingItems ?? []).joined(separator: "\n"))
            }
            if let c = s.costTodayUsd {
                Text(L(String(format: "今日花费 $%.2f", c), String(format: "Today $%.2f", c)))
                    .foregroundStyle(MBStyle.ink2)
                    .help(L("外壳今天 \(s.roundsToday ?? 0) 轮的 Gemini 用量，按官方 API 价换算", "\(s.roundsToday ?? 0) shell rounds today at official API prices"))
            }
            if let at = s.lastCommitAt {
                Text(L("距上次提交 ", "Since last commit ") + MBFormat.elapsed(now - at))
                    .foregroundStyle(MBFormat.ageColor(at, now: now, warn: 6 * 3600, bad: 24 * 3600))
                    .help(L("第 \(s.lastCommitRound ?? 0) 轮提交，之后 \(s.roundsWithoutCommit ?? 0) 轮没有新提交", "Round \(s.lastCommitRound ?? 0); \(s.roundsWithoutCommit ?? 0) rounds without commits since"))
            } else {
                Text(L("外壳跟踪的仓库还没有提交过", "No commits recorded by the shell"))
                    .foregroundStyle(Color(red: 1.0, green: 0.82, blue: 0.30))
            }
            if s.shellAlive == false {
                Text(L("外壳没在运行", "Shell not running")).foregroundStyle(Color(red: 1.0, green: 0.45, blue: 0.40))
            }
        }
        .font(.system(size: 11))
        .lineLimit(1)
    }

    private func boardFields(_ s: MBShell) -> some View {
        let b = s.board
        let rows: [(String, String?)] = b == nil
            ? [(L("下一步", "Next"), s.fallbackNext), (L("在等什么", "Waiting on"), s.fallbackWaiting)]
            : [(L("主线目标", "Goal"), b?.goal), (L("最近结果", "Latest result"), b?.result), (L("下一步", "Next"), b?.next),
               (L("卡点", "Blocker"), b?.blocker), (L("需要主人", "Needs owner"), b?.owner), (L("最后实质进展", "Last progress"), b?.progress)]
        return VStack(alignment: .leading, spacing: 4) {
            ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                if let v = row.1, !v.isEmpty {
                    HStack(alignment: .top, spacing: 6) {
                        Text(row.0).font(.system(size: 11, weight: .semibold)).foregroundStyle(MBStyle.ink3).frame(width: 74, alignment: .leading)
                        Text(v).font(.system(size: 11.5)).foregroundStyle(MBStyle.ink).fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            if let items = s.pendingItems, !items.isEmpty {
                HStack(alignment: .top, spacing: 6) {
                    Text(L("待主人拍板", "Decisions")).font(.system(size: 11, weight: .semibold)).foregroundStyle(Color(red: 1.0, green: 0.70, blue: 0.30)).frame(width: 74, alignment: .leading)
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(Array(items.enumerated()), id: \.offset) { _, it in
                            Text("• " + it).font(.system(size: 11.5)).foregroundStyle(MBStyle.ink).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }
            if b == nil {
                Text(L("这个项目的状态文件还没有「主线看板」一节，上面是从「下一步」「在等什么」里摘的。", "No mainline board section yet; showing Next / Waiting from the state file."))
                    .font(.system(size: 10.5)).foregroundStyle(Color(red: 1.0, green: 0.82, blue: 0.30))
            }
            if let path = s.statePath {
                Button { NSWorkspace.shared.open(URL(fileURLWithPath: path)) } label: {
                    Text(L("打开状态文件", "Open state file") + (s.updatedText.map { "（" + $0 + "）" } ?? ""))
                        .font(.system(size: 10.5)).underline().foregroundStyle(Color(red: 0.55, green: 0.78, blue: 1.0))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 8).fill(MBStyle.card2))
    }

    // MARK: Level 2 — lanes

    private func lanesList(_ p: MBProject, now: Double) -> some View {
        let lanes = p.laneList
        let busy = lanes.filter { $0.status != "idle" }
        let idle = lanes.filter { $0.status == "idle" }
        let showIdle = showIdleLanes.contains(p.key)
        return VStack(alignment: .leading, spacing: 4) {
            if busy.isEmpty {
                Text(L("没有正在跑、等待或待验收的车道", "Nothing running, waiting or awaiting review"))
                    .font(.system(size: 11)).foregroundStyle(MBStyle.ink3)
            }
            ForEach(busy) { lane in laneRow(lane, now: now) }
            if !idle.isEmpty {
                Button {
                    if showIdle { showIdleLanes.remove(p.key) } else { showIdleLanes.insert(p.key) }
                } label: {
                    Text((showIdle ? "▾ " : "▸ ") + L("空闲车道 \(idle.count) 条", "\(idle.count) idle lanes"))
                        .font(.system(size: 11)).foregroundStyle(MBStyle.ink3)
                }
                .buttonStyle(.plain)
                if showIdle { ForEach(idle) { lane in laneRow(lane, now: now) } }
            }
        }
    }

    private func laneRow(_ lane: MBLane, now: Double) -> some View {
        let open = openLanes.contains(lane.id) || expandedLanes.contains(lane.id)
        let color = MBFormat.laneColor(lane.status)
        return VStack(alignment: .leading, spacing: 4) {
            Button {
                if open { expandedLanes.remove(lane.id) } else {
                    expandedLanes.insert(lane.id)
                    monitor.loadDetail(for: lane)
                }
            } label: {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(lane.statusText ?? lane.status)
                            .font(.system(size: 10.5, weight: .bold))
                            .padding(.horizontal, 6).padding(.vertical, 1.5)
                            .background(Capsule().fill(color.opacity(0.22)))
                            .foregroundStyle(color)
                        Text(lane.name).font(.system(size: 12, weight: .semibold)).foregroundStyle(MBStyle.ink).lineLimit(1)
                        Spacer(minLength: 4)
                        Text(lane.kindLabel + (lane.host == "wsl" ? " · WSL" : "")).font(.system(size: 10.5)).foregroundStyle(MBStyle.ink3)
                    }
                    HStack(spacing: 8) {
                        Text(lane.agents.isEmpty
                             ? ((lane.kind == "worktree" || lane.kind == "shell") ? L("没有 agent 在线", "No agent online") : L("脚本（没有模型）", "Script (no model)"))
                             : lane.agents.joined(separator: "、"))
                            .foregroundStyle(MBStyle.ink2)
                        if let s = lane.startedAt {
                            Text(L("开始 ", "Started ") + MBFormat.clock(s, now: now) + (lane.status == "running" ? L(" · 已跑 ", " · running ") + MBFormat.elapsed(now - s) : ""))
                                .foregroundStyle(MBStyle.ink2)
                        }
                    }
                    .font(.system(size: 11))
                    if let doing = lane.doing, !doing.isEmpty {
                        Text(doing).font(.system(size: 11)).foregroundStyle(MBStyle.ink2).lineLimit(open ? 4 : 1)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if open { LaneDetailView(lane: lane, extra: monitor.extras[lane.id], loading: monitor.loadingDetail.contains(lane.id), now: now) }
        }
        .padding(.horizontal, 8).padding(.vertical, 6)
        .background(RoundedRectangle(cornerRadius: 8).fill(MBStyle.card2))
    }
}

// MARK: Level 3 — one lane in full

private struct LaneDetailView: View {
    let lane: MBLane
    let extra: MBLaneExtra?
    let loading: Bool
    let now: Double

    var body: some View {
        let d = lane.info
        VStack(alignment: .leading, spacing: 6) {
            if let spec = specText(d), !spec.isEmpty {
                section(L("任务说明", "Task")) {
                    Text(spec).font(.system(size: 11.5)).foregroundStyle(MBStyle.ink).textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            if let sw = d?.swarm, let members = sw.members, !members.isEmpty {
                section(L("蜂群成员", "Swarm members")) {
                    Text(members.map { [$0.name, $0.provider, $0.model].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ") }.joined(separator: "\n"))
                        .font(.system(size: 11)).foregroundStyle(MBStyle.ink2)
                    if let st = sw.status, !st.isEmpty { Text(L("蜂群状态：", "Status: ") + st + (sw.reason.map { " · " + $0 } ?? "")).font(.system(size: 11)).foregroundStyle(MBStyle.ink2) }
                }
            }
            section(L("位置", "Where")) {
                VStack(alignment: .leading, spacing: 2) {
                    if let p = d?.path ?? d?.cwd { pathLine(p, wsl: lane.host == "wsl") }
                    if let b = extra?.branch ?? d?.branch, !b.isEmpty { Text(L("分支：", "Branch: ") + b).font(.system(size: 11)).foregroundStyle(MBStyle.ink2) }
                    if let tag = d?.tag { Text(L("作业标签：", "Job tag: ") + tag).font(.system(size: 11)).foregroundStyle(MBStyle.ink2) }
                    if let cmd = d?.cmd, !cmd.isEmpty { Text(L("命令：", "Command: ") + cmd).font(.system(size: 10.5, design: .monospaced)).foregroundStyle(MBStyle.ink3).lineLimit(3) }
                    if let workers = d?.workers, !workers.isEmpty {
                        ForEach(Array(workers.enumerated()), id: \.offset) { _, w in
                            Text(L("Orca 派工：", "Orca dispatch: ") + [w.task, w.agent, w.state].compactMap { $0 }.joined(separator: " · "))
                                .font(.system(size: 11)).foregroundStyle(MBStyle.ink2)
                        }
                    }
                    if let wid = d?.worktreeId, !wid.isEmpty {
                        Button { focusWorktree(d) } label: {
                            Text(L("在 Orca 里打开这个工作区", "Open this worktree in Orca")).font(.system(size: 11)).underline()
                                .foregroundStyle(Color(red: 0.55, green: 0.78, blue: 1.0))
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            if let commits = extra?.commits, !commits.isEmpty {
                section(L("最近提交", "Recent commits")) {
                    Text(commits.joined(separator: "\n")).font(.system(size: 10.5, design: .monospaced)).foregroundStyle(MBStyle.ink2).textSelection(.enabled)
                }
            }
            if let arts = artifactPaths(d), !arts.isEmpty {
                section(L("相关产物", "Artifacts")) {
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(arts, id: \.self) { a in
                            Button { NSWorkspace.shared.open(URL(fileURLWithPath: a)) } label: {
                                Text((a as NSString).lastPathComponent).font(.system(size: 11)).underline()
                                    .foregroundStyle(Color(red: 0.55, green: 0.78, blue: 1.0))
                            }
                            .buttonStyle(.plain)
                            .help(a)
                        }
                    }
                }
            }
            if let wl = d?.wslLane { wslSection(wl) }
            let log = extra?.logTail ?? extra?.boardTail ?? d?.preview ?? ""
            if !log.isEmpty || loading {
                section(L("最近日志（末尾约 30 行）", "Recent log (last ~30 lines)")) {
                    if loading && log.isEmpty {
                        Text(L("读取中…", "Loading…")).font(.system(size: 11)).foregroundStyle(MBStyle.ink3)
                    } else {
                        ScrollView(.horizontal, showsIndicators: false) {
                            Text(log).font(.system(size: 10.5, design: .monospaced)).foregroundStyle(MBStyle.ink2).textSelection(.enabled)
                                .fixedSize(horizontal: true, vertical: true)
                        }
                        .padding(6)
                        .background(RoundedRectangle(cornerRadius: 6).fill(Color.black.opacity(0.55)))
                    }
                }
            }
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color(red: 0.08, green: 0.085, blue: 0.10)))
    }

    private func specText(_ d: MBLaneDetail?) -> String? {
        guard let d else { return nil }
        if let note = d.note, !note.isEmpty { return note }
        if let goal = d.swarm?.goal, !goal.isEmpty { return goal }
        var parts: [String] = []
        if let c = d.comment, !c.isEmpty { parts.append(L("卡片备注：", "Card note: ") + c) }
        if let a = d.agents?.first(where: { !($0.prompt ?? "").isEmpty }), let prompt = a.prompt { parts.append(L("交给 agent 的任务：", "Prompt: ") + prompt) }
        if let a = d.agents?.first(where: { !($0.lastMessage ?? "").isEmpty }), let m = a.lastMessage { parts.append(L("最近回复：", "Latest reply: ") + m) }
        return parts.isEmpty ? nil : parts.joined(separator: "\n\n")
    }

    private func artifactPaths(_ d: MBLaneDetail?) -> [String]? {
        if let found = extra?.artifacts, !found.isEmpty { return found.map(\.path) }
        return lane.host == "wsl" ? nil : d?.artifacts?.filter { FileManager.default.fileExists(atPath: $0) }
    }

    private func pathLine(_ p: String, wsl: Bool) -> some View {
        Button {
            if !wsl { NSWorkspace.shared.open(URL(fileURLWithPath: p)) }
        } label: {
            Text((wsl ? "WSL " : "") + p).font(.system(size: 11)).underline(!wsl)
                .foregroundStyle(wsl ? MBStyle.ink2 : Color(red: 0.55, green: 0.78, blue: 1.0)).textSelection(.enabled)
        }
        .buttonStyle(.plain)
    }

    private func wslSection(_ wl: MBWSLLane) -> some View {
        section(L("WSL 进程（\(wl.procCount ?? 0) 个，CPU 合计 \(Int((wl.cpuPct ?? 0).rounded()))%，内存 \(String(format: "%.1f", (wl.rssMb ?? 0) / 1024)) GB）",
                  "WSL processes (\(wl.procCount ?? 0), CPU \(Int((wl.cpuPct ?? 0).rounded()))%, \(String(format: "%.1f", (wl.rssMb ?? 0) / 1024)) GB)")) {
            VStack(alignment: .leading, spacing: 1) {
                if let start = wl.startedAt {
                    Text(L("最久的进程已跑 ", "Oldest process running ") + MBFormat.elapsed(now - start)).font(.system(size: 11)).foregroundStyle(MBStyle.ink2)
                }
                ForEach(wl.procs ?? []) { p in
                    HStack(spacing: 6) {
                        Text(verbatim: String(p.pid)).frame(width: 62, alignment: .leading)
                        Text(String(format: "%5.0f%%", p.cpuPct ?? 0)).frame(width: 48, alignment: .trailing)
                        Text(String(format: "%6.0f MB", p.rssMb ?? 0)).frame(width: 70, alignment: .trailing)
                        Text(p.startedAt.map { MBFormat.elapsed(now - $0) } ?? "—").frame(width: 92, alignment: .leading)
                        Text(p.cmd ?? p.name ?? "").lineLimit(1)
                    }
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundStyle(MBStyle.ink2)
                }
            }
        }
    }

    private func focusWorktree(_ d: MBLaneDetail?) {
        guard let wid = d?.worktreeId, !wid.isEmpty else { return }
        OrcaMonitor.shared.focusWorktreeId(wid, environment: d?.environment == "wsl" ? "wsl" : nil)
    }

    @ViewBuilder
    private func section<C: View>(_ title: String, @ViewBuilder _ content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.system(size: 10.5, weight: .bold)).foregroundStyle(MBStyle.ink3)
            content()
        }
    }
}

// MARK: - Big window

final class MainlineWindowController {
    static let shared = MainlineWindowController()
    private var window: NSWindow?
    private var closeObserver: NSObjectProtocol?

    func show() {
        if window == nil {
            let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 980, height: 760),
                             styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered, defer: false)
            w.title = L("项目主线与并行车道", "Projects & lanes")
            w.isReleasedWhenClosed = false
            w.appearance = NSAppearance(named: .darkAqua)
            w.backgroundColor = NSColor(red: 0.06, green: 0.065, blue: 0.08, alpha: 1)
            let root = ScrollView(.vertical) {
                MainlineBoardView(large: true).padding(14)
            }
            .background(Color(red: 0.06, green: 0.065, blue: 0.08))
            w.contentView = NSHostingView(rootView: root)
            w.center()
            window = w
            // Drop the SwiftUI tree on close so the board's onDisappear runs and polling slows down again.
            closeObserver = NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: w, queue: .main) { [weak self] _ in
                guard let self else { return }
                self.window?.contentView = nil
                self.window = nil
                if let o = self.closeObserver { NotificationCenter.default.removeObserver(o) }
                self.closeObserver = nil
            }
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }
}
