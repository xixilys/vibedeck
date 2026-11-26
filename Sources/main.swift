import Carbon.HIToolbox
import Cocoa
import SwiftUI
import SQLite3

// `VibeDeck --fan-set <rpm>` / `--fan-auto`：由管理员授权后的子进程执行，只碰 SMC 风扇键。
if let code = FanCommandLine.run(CommandLine.arguments) { exit(code) }

// `VibeDeck --install-proxy` / `--uninstall-proxy`：命令行装卸 API 记账代理（与菜单同一条代码路径）
if CommandLine.arguments.contains("--install-proxy") {
    do {
        try ProxyManager.shared.install()
        print("已安装并启动：\(ProxyManager.shared.prefix)  日志 \(ProxyManager.shared.logPath)")
    } catch {
        print("安装失败：\(error.localizedDescription)")
        exit(1)
    }
    exit(0)
}
if CommandLine.arguments.contains("--uninstall-proxy") {
    ProxyManager.shared.uninstall()
    print("已卸载")
    exit(0)
}

// `VibeDeck --sync-prices`：补齐缺价并刷新未被手改的自动价，保留内置完整计价规则。
if CommandLine.arguments.contains("--sync-prices") {
    let home = FileManager.default.homeDirectoryForCurrentUser.path
    let outcome = PriceSync.sync(home: home)
    if !outcome.error.isEmpty { print(outcome.error) }
    print("新增 \(outcome.added.count) 个：" + (outcome.added.isEmpty ? "—" : outcome.added.joined(separator: ", ")))
    print("更新 \(outcome.updated.count) 个：" + (outcome.updated.isEmpty ? "—" : outcome.updated.joined(separator: ", ")))
    print("社区库里也没有 \(outcome.skipped.count) 个：" + (outcome.skipped.isEmpty ? "—" : outcome.skipped.joined(separator: ", ")))
    print("价目表：\(PriceSync.pricesPath(home: home))")
    if !outcome.backupPath.isEmpty { print("备份：\(outcome.backupPath)") }
    exit(outcome.error.isEmpty ? 0 : 1)
}

// Read-only diagnostics wait for discovery explicitly; normal UI readers use the cache.
if CommandLine.arguments.contains("--debug-devices") || CommandLine.arguments.contains("--debug-remote") || CommandLine.arguments.contains("--debug-tasks") || CommandLine.arguments.contains("--debug-board") {
    let discovery = DispatchSemaphore(value: 0)
    RemoteCollector.refreshDiscoveryIfDue(force: true) { discovery.signal() }
    _ = discovery.wait(timeout: .now() + 6)
}

// `VibeDeck --debug-devices`: quota snapshots only, without transcript/history scans or credentials.
if CommandLine.arguments.contains("--debug-devices") {
    let hosts = RemoteCollector.hosts()
    print("Remote devices: \(hosts.count)")
    for host in hosts {
        print("\(RemoteCollector.displayName(for: host)) [\(host)]")
        switch RemoteCollector.pullQuotas(host: host) {
        case .failure(let error): print("  error: \(error.message)")
        case .success(let rows):
            for row in rows {
                func window(_ value: QuotaWindow?) -> String {
                    guard let value else { return "unknown" }
                    return "\(value.usedPct)% captured=\(value.capturedAt.map(String.init(describing:)) ?? "unknown") reset=\(value.resetsAt.map(String.init(describing:)) ?? "unknown") expired=\(value.isExpired())"
                }
                print("  \(row.name) tier=\(row.tier) \(row.detail) 5h=\(window(row.fiveHour)) week=\(window(row.sevenDay)) secondary=\(row.secondaryPoolName) 5h=\(window(row.secondaryFiveHour)) week=\(window(row.secondarySevenDay))")
            }
        }
    }
    exit(0)
}

// `VibeDeck --debug-tasks`: end-to-end live snapshot check across Mac Orca, agy-rounds, WSL Orca, and WSL SSH probes.
if CommandLine.arguments.contains("--debug-tasks") {
    let snap = OrcaMonitor.collectLiveSnapshotSync()
    print("tasks summary: active=\(snap.activeTaskCount) mac=\(snap.macActiveCount) wsl=\(snap.wslActiveCount) blocked=\(snap.blockedTaskCount) recentFailed=\(snap.recentFailedCount) urgentPending=\(snap.urgentPending.count) unreadPending=\(snap.unreadPending.count)")
    for col in snap.collectors {
        let msText = col.latencyMs.map { "\($0)ms" } ?? "-"
        print("collector [\(col.id)] label=\(col.label) ok=\(col.reachable) active=\(col.activeCount) latency=\(msText) detail=\(col.detail) warning=\(col.warning ?? "none")")
    }
    if let wsl = snap.wslSummary {
        print("wsl summary: ok=\(wsl.reachable) memFreeGB=\(wsl.memFreeGB.map { String(format: "%.1f", $0) } ?? "-") diskFreeGB=\((wsl.scratchDiskFreeGB ?? wsl.rootDiskFreeGB).map { String(format: "%.1f", $0) } ?? "-") schedHub=\(wsl.schedHubAlive) warnings=\(wsl.warnings) error=\(wsl.error ?? "none")")
    }
    for task in snap.tasks {
        print("ACTIVE [\(task.host.rawValue)/\(task.source.rawValue)/\(task.status.rawValue)] proj=\(task.project) title=\(task.title) model=\(task.agentOrModel) phase=\(task.phaseText)")
    }
    for item in snap.pending {
        print("PENDING [\(item.kind.rawValue)] title=\(item.title) sub=\(item.subtitle) preview=\(item.preview)")
    }
    for task in snap.recentTasks {
        print("RECENT [\(task.host.rawValue)/\(task.source.rawValue)/\(task.status.rawValue)] proj=\(task.project) title=\(task.title) phase=\(task.phaseText)")
    }
    exit(0)
}

// `VibeDeck --debug-board [--inputs FILE] [--render OUT.png]`: what the 任务观测 board shows, as text (and optionally a PNG).
if CommandLine.arguments.contains("--debug-board") {
    let args = CommandLine.arguments
    func opt(_ name: String) -> String? { args.firstIndex(of: name).flatMap { $0 + 1 < args.count ? args[$0 + 1] : nil } }
    let inputs = opt("--inputs").flatMap { try? Data(contentsOf: URL(fileURLWithPath: $0)) } ?? OrcaMonitor.liveBoardInputsSync()
    guard let script = MainlineMonitor.scriptPath() else { print("vibedeck-mainline.py not found"); exit(1) }
    let (out, err) = MainlineMonitor.runPython(script: script, args: ["--stdin"], stdin: inputs, timeout: 30)
    guard let out, let root = try? MainlineMonitor.decodeRoot(out) else { print("board helper failed: \(err ?? "no output")"); exit(1) }
    let now = Date().timeIntervalSince1970
    for p in root.projects {
        let mix = p.modelMix.map { "\($0.name)x\($0.count)" }.joined(separator: ",")
        print("PROJECT \(p.name) status=\(p.statusKind) worktrees=\(p.worktreeCount) lanes=\(p.laneCount) agents=\(p.activeAgents) mix=[\(mix)] counts=\(p.counts.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: ","))")
        if let s = p.shell {
            print("  shell alive=\(s.shellAlive ?? false) board=\(s.board != nil) now=\(s.board?.now ?? s.fallbackNext ?? "") pending=\(s.pendingCount ?? 0) cost=\(String(format: "%.4f", s.costTodayUsd ?? 0)) roundsToday=\(s.roundsToday ?? 0) lastCommitAgo=\(s.lastCommitAt.map { MBFormat.elapsed(now - $0) } ?? "never") progressAgo=\(s.board?.progressAt.map { MBFormat.elapsed(now - $0) } ?? "-")")
        }
        for l in p.laneList where l.status != "idle" {
            print("  LANE [\(l.status)] \(l.kindLabel) | \(l.name) | agents=\(l.agents.joined(separator: ",")) | wsl=\(l.info?.wslLane?.name ?? "-") procs=\(l.info?.wslLane?.procCount ?? 0)")
        }
    }
    if let qq = root.qq { print("QQ alive=\(qq.alive ?? false) outbox=\(qq.outboxCount ?? 0) stuck=\(qq.outboxStuck ?? 0)") }
    if let path = opt("--render") {
        _ = NSApplication.shared
        MainlineMonitor.shared.inject(root)
        let firstLane = root.projects.first?.laneList.first { $0.status == "running" }?.id
        MainActor.assumeIsolated {
            let pal = NotchPalette(config: NotchConfig.shared, scheme: .light)
            let view = MainlineBoardView(large: true, expandAll: true, openLanes: Set([firstLane].compactMap { $0 }), overridePalette: pal)
                .padding(14).frame(width: 900).background(pal.baseColor)
                .environment(\.colorScheme, pal.isLight ? .light : .dark)
            let renderer = ImageRenderer(content: view)
            renderer.scale = 2
            if let img = renderer.nsImage, let tiff = img.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff),
               let png = rep.representation(using: .png, properties: [:]) {
                try? png.write(to: URL(fileURLWithPath: path))
                print("rendered \(path)")
            }
        }
    }
    exit(0)
}

// `VibeDeck --debug-hud [--live] [--render-dir DIR]`: render capsule & expanded HUD states (real live data with `--live`).
if CommandLine.arguments.contains("--debug-hud") {
    let args = CommandLine.arguments
    let isLive = args.contains("--live")
    func opt(_ name: String) -> String? { args.firstIndex(of: name).flatMap { $0 + 1 < args.count ? args[$0 + 1] : nil } }
    let outDir = opt("--render-dir") ?? "/tmp/vibedeck-hud-shots"
    let requestedFontScale = opt("--font-scale").flatMap(Double.init)
    try? FileManager.default.createDirectory(atPath: outDir, withIntermediateDirectories: true)

    let now = Date().timeIntervalSince1970
    let inputs = OrcaMonitor.liveBoardInputsSync()
    let mbRoot: MBRoot? = {
        guard let script = MainlineMonitor.scriptPath() else { return nil }
        let (out, _) = MainlineMonitor.runPython(script: script, args: ["--stdin"], stdin: inputs, timeout: 25)
        return out.flatMap { try? MainlineMonitor.decodeRoot($0) }
    }()

    if isLive {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let dSem = DispatchSemaphore(value: 0)
        RemoteCollector.refreshDiscoveryIfDue(force: true) { dSem.signal() }
        _ = dSem.wait(timeout: .now() + 6)

        UsageHistory.shared.refreshNow()
        let history = UsageHistory.shared.snapshot()
        let report = ProcessScanner.shared.scan(panelVisible: true, forceSlow: true)
        AccountMonitor.shared.record(report: report)
        let health = NerfDetector.shared.refreshNow(history: history)
        let liveOrca = OrcaMonitor.collectLiveSnapshotSync()
        let paused = NotchHoldReader.load()

        let vmHosts = VM2APIQuota.configuredHosts()
        let vmCodexPath = VM2APIQuota.configuredCodexPath()
        let vmDbPath = VM2APIQuota.configuredDBPath()
        var vmAccounts: [VM2APIQuota.Account] = []
        for host in vmHosts {
            if case .success(let env) = VM2APIQuota.fetch(host: host, codexPath: vmCodexPath, dbPath: vmDbPath) {
                vmAccounts += env.accounts
            }
        }

        let effQuotas = AccountMonitor.shared.snapshot().isEmpty ? AccountUsage.quotaObservations(report: report) : AccountMonitor.shared.snapshot()
        let accountCards = AccountPresentation.currentCards(
            usage: history.accountUsage, quotas: effQuotas, presence: report.accountPresence, now: now
        )
        let plans = PlanQuota.collect(local: report.detectedLLMs, remote: report.remoteLLMs, now: now)
        let monitored = UserDefaults.standard.string(forKey: "vg.monitoredSubs") ?? ""
        let mode = DisplayCurrency(rawValue: UserDefaults.standard.string(forKey: DisplayCurrency.defaultsKey) ?? "usd") ?? .usd
        let quote = ExchangeQuote.cached(home: home, now: now)

        let quotaSummary = NotchQuotaSummary.build(
            accountCards: accountCards, plans: plans, vmAccounts: vmAccounts,
            history: history, monitoredSubsRaw: monitored, currencyMode: mode, quote: quote, now: now
        )
        let unconfirmed = AccountPresentation.unconfirmedLogins(from: report.accountPresence, now: now)
        let grouped = NotchIssue.collectGrouped(
            orca: liveOrca, quota: quotaSummary, mainline: mbRoot, health: health,
            unconfirmedLogins: unconfirmed, pausedProjects: paused, dismissedIDs: [], now: now
        )

        _ = NSApplication.shared
        MainActor.assumeIsolated {
            let cfg = NotchConfig.shared
            let savedScaleObj = UserDefaults.standard.object(forKey: UITheme.scaleKey)
            let prevFontScale = cfg.fontScale
            defer {
                if let savedScaleObj {
                    UserDefaults.standard.set(savedScaleObj, forKey: UITheme.scaleKey)
                } else {
                    UserDefaults.standard.removeObject(forKey: UITheme.scaleKey)
                }
                cfg.fontScale = prevFontScale
            }
            if let requestedFontScale {
                cfg.fontScale = min(1.5, max(0.85, requestedFontScale))
            }
            cfg.style = .menuBar
            cfg.surface = .lightPaper
            if let mbRoot { MainlineMonitor.shared.inject(mbRoot) }

            let liveRunning = NotchHUDController.liveRunningTasks(from: liveOrca)
            let capModel = NotchHUDController.capsuleModel(
                decisions: grouped.decisions,
                problems: grouped.problems,
                runningCount: liveRunning.count,
                acknowledgedCount: grouped.acknowledged.count,
                hasInitialScan: true,
                orca: liveOrca
            )
            let fs = CGFloat(cfg.fontScale)
            let capLayout = NotchHUDController.capsuleLayout(model: capModel, hasToast: false, fontScale: fs)
            print("LIVE CAPSULE MODEL: dot=\(capModel.dot) running=\(capModel.runningCount) decisions=\(capModel.decisionCount) criticalPhrase=\"\(capModel.criticalPhrase ?? "")\" fontScale=\(cfg.fontScale) width=\(capLayout.totalWidth)")
            print("LIVE RUNNING ITEMS (\(liveRunning.count)):")
            for (idx, t) in liveRunning.enumerated() {
                let plain = NotchPlainText.plainRunningTaskTitle(t)
                print("  [\(idx + 1)] proj=\(t.project) host=\(t.host.rawValue) source=\(t.source.rawValue) id=\(t.id) pane=\(t.paneKey ?? "-") pid=\(t.pid.map(String.init) ?? "-") plain=\"\(plain.label): \(plain.detail)\" rawTitle=\"\(t.title)\"")
            }
            print("LIVE DECISION ITEMS (\(grouped.decisions.count)):")
            for (idx, d) in grouped.decisions.enumerated() {
                print("  [\(idx + 1)] proj=\(d.projectOrSource) cat=\(d.categoryLabel) id=\(d.id) title=\"\(d.title)\" since=\(d.sinceAt.map { String(Int($0)) } ?? "-")")
            }
            print("LIVE PROBLEM ITEMS (\(grouped.problems.count)):")
            for (idx, p) in grouped.problems.enumerated() {
                print("  [\(idx + 1)] [\(p.severity == .critical ? "CRIT" : "WARN")/\(p.categoryLabel)] proj=\(p.projectOrSource) short=\"\(NotchPlainText.shortCriticalCapsulePhrase(for: p))\" title=\"\(p.title)\" time=\(p.timeNote ?? "-")")
            }
            print("LIVE PAUSED ITEMS (\(grouped.paused.count)):")
            for p in grouped.paused {
                print("  [\(p.categoryLabel)] \(p.projectOrSource) | \(p.title)")
            }
            print("LIVE EXPIRED DECISIONS (\(grouped.expired.count)):")
            for e in grouped.expired {
                print("  [EXPIRED] \(e.projectOrSource) | \(e.title)")
            }
            print("LIVE QUOTA POOLS (\(quotaSummary.pools.count)):")
            for p in quotaSummary.pools {
                print("  \(NotchPlainText.poolDisplayName(p)): 7d=\(p.remaining7d.map(String.init) ?? "-")% 5h=\(p.remaining5h.map(String.init) ?? "-")% reset=\(p.resetText)")
            }
            print("LIVE SPEND: cost=\(quotaSummary.todayCostText) tokens=\(quotaSummary.todayTokensText) turns=\(quotaSummary.todayTurns)")
            print("LIVE TOKEN SHARES: " + quotaSummary.todayTokenShares.map { "\($0.tool)=\($0.tokensText)" }.joined(separator: ", "))
            print("LIVE DEVICE ROWS: " + quotaSummary.deviceRows.map { "\($0.label)=\($0.tokensText)" }.joined(separator: ", "))

            @MainActor func writePNG<V: View>(_ view: V, name: String) {
                let renderer = ImageRenderer(content: view.environment(\.colorScheme, .light))
                renderer.scale = 2
                guard let img = renderer.nsImage,
                      let tiff = img.tiffRepresentation,
                      let rep = NSBitmapImageRep(data: tiff),
                      let png = rep.representation(using: .png, properties: [:]) else {
                    print("failed to render \(name)")
                    return
                }
                let dest = URL(fileURLWithPath: outDir).appendingPathComponent(name)
                try? png.write(to: dest)
                print("rendered \(dest.path)")
            }

            let expW = NotchHUDController.expandedWidth(fontScale: fs)
            let placement = NotchGeometry.Placement(
                frame: NSRect(x: 0, y: 0, width: expW, height: 440),
                collapsedWidth: 200, collapsedHeight: 30,
                expandedWidth: expW, expandedHeight: 440,
                hasHardwareNotch: false, usesConcaveNotch: false,
                notchWidth: 0, notchHeight: 30, leftWingWidth: 0, rightWingWidth: 0, topClearance: 0
            )
            let liveState = NotchHUDState()
            liveState.visualExpandedScreenID = 1
            liveState.panelExpandedScreenID = 1
            liveState.placements[1] = placement
            liveState.mainline = mbRoot
            liveState.orca = liveOrca
            liveState.quota = quotaSummary
            liveState.health = health
            liveState.unconfirmedLogins = unconfirmed
            liveState.scanReport = report
            liveState.pausedProjects = paused
            liveState.hasInitialScan = true
            liveState.runningTasks = liveRunning
            liveState.decisions = grouped.decisions
            liveState.problems = grouped.problems
            liveState.issues = grouped.active
            liveState.acknowledgedIssues = grouped.acknowledged
            liveState.pausedIssues = grouped.paused

            let vitals = NotchVitalsStore()
            vitals.vitals = NotchSystemVitals(
                cpuPct: SystemMonitor.shared.latest.cpu.map { max(0, min(100, Int(round($0 * 100)))) },
                freeMemPct: report.freePercentage,
                diskFreeGB: report.diskFreeGB
            )

            @MainActor func renderLiveTab(_ tab: NotchHubTab, name: String) {
                liveState.activeTab = tab
                let h = NotchHUDController.expandedHeight(for: liveState, fontScale: fs)
                var p = placement
                p.frame.size.width = expW
                p.expandedWidth = expW
                p.frame.size.height = h
                p.expandedHeight = h
                liveState.placements[1] = p
                writePNG(NotchHUDController.makePreviewHubView(state: liveState, vitals: vitals, config: cfg), name: name)
            }

            liveState.activeTab = NotchHUDController.defaultTab(decisionsCount: grouped.decisions.count, problemsCount: grouped.problems.count)
            writePNG(NotchHUDController.makePreviewCapsuleView(state: liveState, config: cfg), name: "live_capsule.png")

            renderLiveTab(.decisions, name: "live_panel_decisions.png")
            renderLiveTab(.projects, name: "live_panel_running.png")
            renderLiveTab(.issues, name: "live_panel_issues.png")
            renderLiveTab(.quotas, name: "live_panel_quotas.png")
            renderLiveTab(.settings, name: "live_panel_settings.png")
        }
        exit(0)
    }

    _ = NSApplication.shared
    MainActor.assumeIsolated {
        let cfg = NotchConfig.shared
        cfg.style = .menuBar
        cfg.surface = .lightPaper
        if let mbRoot { MainlineMonitor.shared.inject(mbRoot) }

        @MainActor func writePNG<V: View>(_ view: V, name: String) {
            let renderer = ImageRenderer(content: view.environment(\.colorScheme, .light))
            renderer.scale = 2
            guard let img = renderer.nsImage,
                  let tiff = img.tiffRepresentation,
                  let rep = NSBitmapImageRep(data: tiff),
                  let png = rep.representation(using: .png, properties: [:]) else {
                print("failed to render \(name)")
                return
            }
            let dest = URL(fileURLWithPath: outDir).appendingPathComponent(name)
            try? png.write(to: dest)
            print("rendered \(dest.path)")
        }

        let placement = NotchGeometry.Placement(
            frame: NSRect(x: 0, y: 0, width: 680, height: 440),
            collapsedWidth: 200, collapsedHeight: 30,
            expandedWidth: 680, expandedHeight: 440,
            hasHardwareNotch: false, usesConcaveNotch: false,
            notchWidth: 0, notchHeight: 30, leftWingWidth: 0, rightWingWidth: 0, topClearance: 0
        )

        // 1) Issue state (blocked project + exhausted pool + model check + unconfirmed logins + merged DSE-RSI)
        let issueState = NotchHUDState()
        issueState.visualExpandedScreenID = 1
        issueState.panelExpandedScreenID = 1
        issueState.placements[1] = placement
        issueState.mainline = mbRoot

        let alertInfo = BotAlertInfo(
            dedupKey: "skv-sol-pregpu-audit-r7",
            source: "agy",
            sourceLabel: "AGY",
            urgent: true,
            badge: "Splice卡住",
            createdAt: now - (72 * 60),
            expiresAt: now + 3600,
            stickyPillSec: 0,
            target: BotAlertTarget(kind: "orca_pane", cwd: "/Volumes/remote/project/SpliceKV"),
            kind: "blocked",
            project: "SpliceKV",
            options: [],
            sound: "alert",
            filePath: nil
        )
        let botItem = OrcaPendingItem(
            id: "bot:skv-1",
            kind: .botAlert,
            title: "SpliceKV 上卡前盲审发现信号锁自锁问题",
            subtitle: "SpliceKV · AGY",
            preview: "信号处理函数重入同一把文件锁导致无法清收租约，需要调整退出时序。",
            worktreeId: nil, paneKey: nil, orcaSessionId: nil, messageId: nil,
            updatedAt: now - (72 * 60),
            environment: nil,
            botAlert: alertInfo
        )
        var snapIssue = OrcaSnapshot()
        snapIssue.reachable = true
        snapIssue.pending = [botItem]
        snapIssue.collectors = [
            CollectorHealth(id: "mac-orca", label: "Mac Orca", reachable: true, latencyMs: 120, updatedAt: now, activeCount: 3, detail: "运行 3", warning: nil),
            CollectorHealth(id: "wsl-tasks", label: "WSL 运行态", reachable: true, latencyMs: 280, updatedAt: now, activeCount: 1, detail: "运行 1", warning: nil),
        ]
        let mergedDseName = OrcaMonitor.canonicalProjectName("科研｜DSE RSI", repo: "dse_harness")
        snapIssue.tasks = [
            MonitoredTask(
                id: "orca-mac:dse1", host: .mac, hostLabel: "Mac", source: .orcaAgent, status: .running,
                project: mergedDseName, title: mergedDseName, agentOrModel: "antigravity",
                phaseText: "", logTail: "",
                startedAt: now - 1200, lastActivityAt: now - 40,
                pid: nil, rssMB: nil, cwd: nil, logPath: nil,
                terminalHandle: nil, worktreeId: nil, paneKey: nil, environment: nil, commandPreview: nil
            ),
            MonitoredTask(
                id: "orca-mac:dse2", host: .wsl, hostLabel: "WSL", source: .wslAgent, status: .running,
                project: OrcaMonitor.canonicalProjectName("DSE-RSI"), title: "DSE-RSI", agentOrModel: "claude",
                phaseText: "双线主干底座联测与开发集消融对照进行中", logTail: "",
                startedAt: now - 900, lastActivityAt: now - 20,
                pid: nil, rssMB: nil, cwd: nil, logPath: nil,
                terminalHandle: nil, worktreeId: nil, paneKey: nil, environment: nil, commandPreview: nil
            ),
            MonitoredTask(
                id: "orca-mac:skv1", host: .mac, hostLabel: "Mac", source: .orcaAgent, status: .running,
                project: "SpliceKV", title: "SpliceKV", agentOrModel: "claude",
                phaseText: "A100 首批基线已完成并同步，正推进下一组实验", logTail: "",
                startedAt: now - 1800, lastActivityAt: now - 120,
                pid: nil, rssMB: nil, cwd: nil, logPath: nil,
                terminalHandle: nil, worktreeId: nil, paneKey: nil, environment: nil, commandPreview: nil
            ),
        ]
        issueState.orca = snapIssue

        let pAgy3p = NotchPoolQuota(id: "plan:Antigravity:3p", shortName: "Agy·3P", fullName: "Antigravity 3P", remaining7d: 0, remaining5h: 0, resetText: "2d 4h", tint: .red, capturedAt: now - 60)
        let pGlm = NotchPoolQuota(id: "plan:GLM:", shortName: "GLM", fullName: "GLM Coding Pro", remaining7d: 55, remaining5h: 38, resetText: "4d", tint: .green, capturedAt: now - 60)
        let pCodex = NotchPoolQuota(id: "acct:codex", shortName: "Codex", fullName: "Codex Pro", remaining7d: 82, remaining5h: 90, resetText: "5d", tint: .blue, capturedAt: now - 60)
        issueState.quota = NotchQuotaSummary(overallRemainingPct: 46, tightestPool: pAgy3p, pools: [pAgy3p, pGlm, pCodex], deviceRows: [], todayTokensText: "1.2 亿", todayCostText: "$42")

        var nerf = NerfReport()
        nerf.status = .watch
        nerf.headline = "检测到推理档位波动"
        nerf.capturedAt = now - 300
        nerf.findings = [
            NerfFinding(id: "f1", source: "Codex", severity: .soft, title: "未改设置，推理级别变了", detail: "high → medium", timestamp: now - 300, session: "SpliceKV")
        ]
        issueState.health = nerf
        issueState.unconfirmedLogins = [
            AccountPresence(deviceID: "local", tool: "Claude", state: .unknown, account: nil, sampledAt: now - 600, basis: .statusUnavailable, method: nil),
            AccountPresence(deviceID: "wsl", tool: "Codex", state: .loggedIn, account: nil, sampledAt: now - 900, basis: .identityUnavailable, method: "chatgpt"),
        ]
        let issueGrouped = NotchIssue.collectGrouped(
            orca: issueState.orca, quota: issueState.quota, mainline: issueState.mainline,
            health: issueState.health, unconfirmedLogins: issueState.unconfirmedLogins, now: now
        )
        issueState.hasInitialScan = true
        issueState.runningTasks = NotchHUDController.liveRunningTasks(from: issueState.orca)
        issueState.decisions = issueGrouped.decisions
        issueState.problems = issueGrouped.problems
        issueState.issues = issueGrouped.active

        let vitals = NotchVitalsStore()
        vitals.vitals = NotchSystemVitals(cpuPct: 34, freeMemPct: 42, diskFreeGB: 120)

        issueState.activeTab = .issues
        writePNG(NotchHUDController.makePreviewCapsuleView(state: issueState, config: cfg), name: "capsule_issue.png")
        writePNG(NotchHUDController.makePreviewHubView(state: issueState, vitals: vitals, config: cfg), name: "panel_issues.png")

        issueState.activeTab = .projects
        writePNG(NotchHUDController.makePreviewHubView(state: issueState, vitals: vitals, config: cfg), name: "panel_projects.png")

        // 2) Quota-empty state capsule (no project blocked, Antigravity 3P exhausted is top issue)
        let quotaEmptyState = NotchHUDState()
        quotaEmptyState.orca = snapIssue
        quotaEmptyState.orca.pending = []
        quotaEmptyState.quota = issueState.quota
        quotaEmptyState.health = nerf
        quotaEmptyState.unconfirmedLogins = issueState.unconfirmedLogins
        let quotaGrouped = NotchIssue.collectGrouped(
            orca: quotaEmptyState.orca, quota: quotaEmptyState.quota, mainline: nil,
            health: quotaEmptyState.health, unconfirmedLogins: quotaEmptyState.unconfirmedLogins, now: now
        )
        quotaEmptyState.hasInitialScan = true
        quotaEmptyState.runningTasks = NotchHUDController.liveRunningTasks(from: quotaEmptyState.orca)
        quotaEmptyState.decisions = quotaGrouped.decisions
        quotaEmptyState.problems = quotaGrouped.problems
        quotaEmptyState.issues = quotaGrouped.active
        writePNG(NotchHUDController.makePreviewCapsuleView(state: quotaEmptyState, config: cfg), name: "capsule_quota_empty.png")

        // 3) Healthy state capsule
        let okState = NotchHUDState()
        okState.orca = snapIssue
        okState.orca.pending = []
        okState.quota = NotchQuotaSummary(overallRemainingPct: 78, tightestPool: pGlm, pools: [pGlm, pCodex], deviceRows: [], todayTokensText: "8200 万", todayCostText: "$18")
        okState.hasInitialScan = true
        okState.runningTasks = NotchHUDController.liveRunningTasks(from: okState.orca)
        okState.issues = []
        writePNG(NotchHUDController.makePreviewCapsuleView(state: okState, config: cfg), name: "capsule_ok.png")
    }
    exit(0)
}
if CommandLine.arguments.contains("--debug-remote") {
    var lines: [String] = []
    lines.append("采集脚本: " + (RemoteCollector.script() == nil ? "读不到" : "已找到"))
    lines.append("主机列表: \(RemoteCollector.hosts())")
    func appendSpeeds(_ records: [UsageHistory.Record], to lines: inout [String]) {
        let cutoff = Date().timeIntervalSince1970 - 86400
        let grouped = Dictionary(grouping: records.filter { $0.timestamp >= cutoff && $0.timestamp <= Date().timeIntervalSince1970 }, by: { "\($0.source) / \($0.model)" })
        for key in grouped.keys.sorted() {
            let speeds = grouped[key]!.compactMap { $0.timing?.speed(output: $0.usage.out, proxy: false) }
            guard !speeds.isEmpty else { continue }
            lines.append(String(format: "  %@: estimated tok/s p50=%.1f p90=%.1f n=%d (24h)", key,
                                PerformanceStats.percentile(speeds, 0.5)!, PerformanceStats.percentile(speeds, 0.9)!, speeds.count))
        }
    }
    for host in RemoteCollector.hosts() {
        switch RemoteCollector.pullUsage(host: host, since: 0) {
        case .success(let pull):
            lines.append("\(host): OpenCode 成功 \(pull.records.count) 条 · maxUpdated=\(pull.maxUpdated)")
            appendSpeeds(pull.records, to: &lines)
        case .failure(let reason): lines.append("\(host): OpenCode 失败 · \(reason.message)")
        }
        switch RemoteCollector.pullCLIRecords(host: host, since: Int64((Date().timeIntervalSince1970 - 86400) * 1000)) {
        case .success(let pull):
            lines.append("\(host): CLI 成功 \(pull.records.count) 条 · maxMtime=\(pull.maxMtime)")
            appendSpeeds(pull.records, to: &lines)
        case .failure(let reason): lines.append("\(host): CLI 失败 · \(reason.message)")
        }
    }
    let text = lines.joined(separator: "\n") + "\n"
    try? text.write(toFile: "/tmp/vibedeck-remote-debug.txt", atomically: true, encoding: .utf8)
    print(text, terminator: "")
    exit(0)
}

// `VibeDeck --debug-usage`：采集一次后打印各来源的首字样本、今日用量和历史累计，排查哪些来源没有接通。
if CommandLine.arguments.contains("--debug-usage") {
    _ = NSApplication.shared
    let discovered = DispatchSemaphore(value: 0)
    RemoteCollector.refreshDiscoveryIfDue(force: true) { discovered.signal() }
    _ = discovered.wait(timeout: .now() + 6)
    UsageHistory.shared.start()
    var waited = 0.0
    while (UsageHistory.shared.snapshot().capturedAt == 0 || UsageHistory.shared.snapshot().isScanning) && waited < 400 {
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.5)); waited += 0.5
    }
    let h = UsageHistory.shared.snapshot(), now = Date().timeIntervalSince1970
    print("hosts:", RemoteCollector.hosts())
    print("== turn latencies by source (count / last 1h ok / newest age s)")
    for (source, rows) in Dictionary(grouping: h.turnLatencies, by: \.source).sorted(by: { $0.key < $1.key }) {
        let recent = rows.filter { !$0.failed && $0.milliseconds > 0 && $0.timestamp >= now - 3600 }
        print("  \(source): \(rows.count) / \(recent.count) / \(Int(now - (rows.map(\.timestamp).max() ?? 0)))")
    }
    print("== proxy performance samples by source:", Dictionary(grouping: h.performance, by: \.source).mapValues(\.count))
    print("== today (account ledger) by source")
    for (source, t) in h.accountUsage.todayBySource.sorted(by: { $0.key < $1.key }) {
        print("  \(source): \(t.usage.tokenTotal) tok · \(t.requests) req · \(t.equivalentCostByCurrency)")
    }
    print("== today (history) by source")
    for (source, t) in h.todayBySource.sorted(by: { $0.key < $1.key }) { print("  \(source): \(t.tokenTotal) tok · \(t.turns) turns") }
    print("== all-time totals by source")
    for (source, t) in h.totals.sorted(by: { $0.key < $1.key }) { print("  \(source): \(t.tokenTotal) tok · \(t.turns) turns · \(h.costBySource[source] ?? [:])") }
    print("== today by model (API-equivalent)")
    let todayKey = UsageHistory.dayKey(timestamp: now)
    var byModel: [String: (tokens: Int64, requests: Int, cost: [String: Double], sources: Set<String>)] = [:]
    for (source, models) in h.modelUsageDays[todayKey] ?? [:] {
        for (model, use) in models {
            var row = byModel[model] ?? (0, 0, [:], [])
            row.tokens += use.usage.tokenTotal; row.requests += use.requests
            row.sources.insert(source)
            for (currency, value) in use.costByCurrency { row.cost[currency, default: 0] += value }
            byModel[model] = row
        }
    }
    for (model, row) in byModel.sorted(by: { $0.value.tokens > $1.value.tokens }).prefix(20) {
        print("  \(model): \(row.tokens) tok · \(row.requests) req · \(row.cost) · \(row.sources.sorted().joined(separator: ", "))")
    }
    print("notes:", h.sourceNotes, "error:", h.error)
    exit(0)
}

// `VibeDeck --bench-history [scans]`：不开 UI，对一份缓存副本跑 N 次历史扫描并打印各阶段耗时。
// 用法：VIBEGAUGE_HISTORY_CACHE=/tmp/vgbench/usage-daily.json VibeDeck.app/Contents/MacOS/VibeDeck --bench-history 2
if CommandLine.arguments.contains("--bench-history") {
    let scans = max(1, CommandLine.arguments.compactMap { Int($0) }.first ?? 2)
    let cache = ProcessInfo.processInfo.environment["VIBEGAUGE_HISTORY_CACHE"]
        ?? "\(FileManager.default.homeDirectoryForCurrentUser.path)/.config/vibedeck/usage-daily.json"
    print("cache: \(cache)  scans: \(scans)")
    let history = UsageHistory(cachePath: cache)
    func footprintMB() -> Double {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let kr = withUnsafeMutablePointer(to: &info) { ptr in
            ptr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        return kr == KERN_SUCCESS ? Double(info.phys_footprint) / 1_048_576 : -1
    }
    for index in 0..<scans {
        let started = Date()
        var cpuBefore = rusage()
        getrusage(RUSAGE_SELF, &cpuBefore)
        history.refreshNow()
        let snap = history.snapshot()
        let b = history.benchmark
        var usage = rusage()
        getrusage(RUSAGE_SELF, &usage)
        let wall = Date().timeIntervalSince(started)
        let cpu = { (u: rusage) in Double(u.ru_utime.tv_sec + u.ru_stime.tv_sec) + Double(u.ru_utime.tv_usec + u.ru_stime.tv_usec) / 1_000_000 }
        print(String(format: "scan %d/%d  wall %.2fs  cpu %.2fs  maxrss %.0f MB", index + 1, scans, wall,
                     cpu(usage) - cpu(cpuBefore), Double(usage.ru_maxrss) / 1_048_576))
        print(String(format: "  phases: load %.2f  discover %.2f  process %.2f  ingest %.2f  remote %.2f  freeze %.2f  snapshot %.2f",
                     b?.loadCache ?? 0, b?.discoverFiles ?? 0, b?.processFiles ?? 0, b?.ingest ?? 0, b?.remote ?? 0, b?.freeze ?? 0, b?.snapshot ?? 0))
        print(String(format: "  pricing %.2f", b?.pricing ?? 0))
        print(String(format: "  summary: winners %.2f  files %.2f  merge %.2f  aggregate %.2f",
                     b?.winnerScan ?? 0, b?.fileSummary ?? 0, b?.merge ?? 0, b?.aggregate ?? 0))
        print("  data: files \(b?.files ?? 0)  summaries \(b?.fileSummaries ?? 0)  records \(b?.records ?? 0)  frozen \(b?.frozenBuckets ?? 0)  points \(b?.points ?? 0)  identified \(b?.identified ?? 0)  duplicates \(b?.duplicates ?? 0)  groups \(b?.groups ?? 0)  days \(snap.days.count)")
        let nowTS = Date().timeIntervalSince1970
        let ages = snap.accountUsage.points.map { (nowTS - $0.timestamp) / 86400 }
        let le7 = ages.filter { $0 < 7 }.count
        let le35 = ages.filter { $0 < 35 }.count
        let le90 = ages.filter { $0 < 90 }.count
        print("  point age days: <=7d \(le7)  <=35d \(le35)  <=90d \(le90)  total \(ages.count)  stride \(MemoryLayout<AccountUsagePoint>.stride)B")
    }
    malloc_zone_pressure_relief(nil, 0)
    print(String(format: "resident footprint after relief: %.1f MB", footprintMB()))
    if let hold = Int(ProcessInfo.processInfo.environment["VG_BENCH_HOLD"] ?? ""), hold > 0 {
        print("pid \(getpid()) holding \(hold)s")
        fflush(stdout)
        sleep(UInt32(hold))
    }
    exit(0)
}

// `VibeDeck --bench-process [n]`：顺序跑 n 次后台巡检，逐次打印 CPU，用来定位扫描本身的成本。
if CommandLine.arguments.contains("--bench-process") {
    let scans = max(1, CommandLine.arguments.compactMap { Int($0) }.first ?? 3)
    let forceSlow = CommandLine.arguments.contains("slow")
    let cpu = { (u: rusage) in Double(u.ru_utime.tv_sec + u.ru_stime.tv_sec) + Double(u.ru_utime.tv_usec + u.ru_stime.tv_usec) / 1_000_000 }
    for index in 0..<scans {
        var before = rusage()
        getrusage(RUSAGE_SELF, &before)
        let started = Date()
        let report = ProcessScanner.shared.scan(refreshRemote: false, panelVisible: false, forceSlow: forceSlow)
        var after = rusage()
        getrusage(RUSAGE_SELF, &after)
        print(String(format: "process scan %d/%d  wall %.2fs  cpu %.2fs  orphans %d  mcp %d  llms %d",
                     index + 1, scans, Date().timeIntervalSince(started), cpu(after) - cpu(before),
                     report.orphans.count, report.activeMCPProcessCount, report.detectedLLMs.count))
        if forceSlow {
            let profile = ProcessScanner.shared.lastSlowProfile.sorted { $0.key < $1.key }
                .map { String(format: "%@ %.2f", $0.key, $0.value) }.joined(separator: "  ")
            print("  slow profile: \(profile)")
        }
    }
    exit(0)
}

// `VibeDeck --bench-live [seconds]`：后台按菜单栏的真实节奏跑一遍采集，不开 UI，打印 CPU/内存。
// 用 VG_BENCH_SKIP=history,network,process,system,monitors 逐项排除，定位是哪一路在耗电。
if CommandLine.arguments.contains("--bench-live") {
    let seconds = max(5.0, Double(ProcessInfo.processInfo.environment["VG_BENCH_SECONDS"] ?? "") ?? 60)
    let skip = Set((ProcessInfo.processInfo.environment["VG_BENCH_SKIP"] ?? "").split(separator: ",").map(String.init))
    let cpu = { (u: rusage) in Double(u.ru_utime.tv_sec + u.ru_stime.tv_sec) + Double(u.ru_utime.tv_usec + u.ru_stime.tv_usec) / 1_000_000 }
    print("bench-live \(Int(seconds))s  skip=\(skip.sorted().joined(separator: ","))")
    if !skip.contains("network") { NetworkScanner.shared.start() }
    if !skip.contains("system") { SystemMonitor.shared.start() }
    if !skip.contains("history") { UsageHistory.shared.start() }
    if !skip.contains("monitors") {
        ExternalDiskMonitor.shared.start()
        VM2APIQuotaStore.shared.start()
        NerfDetector.shared.start()
        ExchangeRates.shared.refreshIfNeeded()
    }
    var processScanInFlight = false
    if !skip.contains("process") {
        let timer = Timer(timeInterval: 8, repeats: true) { _ in
            guard !processScanInFlight else { return }
            processScanInFlight = true
            DispatchQueue.global(qos: .userInitiated).async {
                _ = ProcessScanner.shared.scan(refreshRemote: false, panelVisible: false)
                processScanInFlight = false
            }
        }
        RunLoop.main.add(timer, forMode: .common)
    }
    // 冷启动的首扫/首次探测可达 30 s CPU；先让它们跑完，再测量稳定态，否则平均值全是冷启动。
    let warmup = max(10, Int(ProcessInfo.processInfo.environment["VG_BENCH_WARMUP"] ?? "") ?? 60)
    print("warmup \(warmup)s")
    RunLoop.current.run(until: Date().addingTimeInterval(Double(warmup)))
    var before = rusage()
    getrusage(RUSAGE_SELF, &before)
    RunLoop.current.run(until: Date().addingTimeInterval(seconds))
    var after = rusage()
    getrusage(RUSAGE_SELF, &after)
    let wall = seconds
    print(String(format: "bench-live done: avg CPU %.1f%%  cpu %.2fs / %.0fs  maxrss %.0f MB",
                 100 * (cpu(after) - cpu(before)) / wall, cpu(after) - cpu(before), wall,
                 Double(after.ru_maxrss) / 1_048_576))
    if !skip.contains("history") {
        let snap = UsageHistory.shared.snapshot()
        print("history: points \(snap.accountUsage.points.count) scanning \(snap.isScanning) captured \(Int(snap.capturedAt))")
    }
    exit(0)
}

// `VibeDeck --debug-vm2api`：真实走一次 jp-elaina 的 Codex 额度缓存 + Claude 账号库，打印解析结果。
// `--debug-claude-vm` 保留为兼容别名。
if CommandLine.arguments.contains("--debug-vm2api") || CommandLine.arguments.contains("--debug-claude-vm") {
    _ = NSApplication.shared
    let store = VM2APIQuotaStore.shared
    store.refreshIfNeeded(force: true)
    var waited = 0.0
    while store.snapshot.attemptedAt == 0 && waited < 30 {
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.1)); waited += 0.1
    }
    print("hosts:", VM2APIQuota.configuredHosts())
    print("codex:", VM2APIQuota.configuredCodexPath(), "db:", VM2APIQuota.configuredDBPath())
    print("error:", store.snapshot.error.isEmpty ? "—" : store.snapshot.error)
    if !store.snapshot.claudeError.isEmpty { print("claude error:", store.snapshot.claudeError) }
    if !store.snapshot.codexError.isEmpty { print("codex error:", store.snapshot.codexError) }
    for account in store.snapshot.accounts {
        func window(_ q: QuotaWindow?) -> String {
            guard let q else { return "—" }
            return "\(q.usedPct)% reset=\(q.resetsAt.map { String(format: "%.0f", $0) } ?? "?") captured=\(q.capturedAt.map { String(format: "%.0f", $0) } ?? "?")"
        }
        print("  \(account.title) 5h=\(window(account.fiveHour)) week=\(window(account.sevenDay)) note=\(account.note)")
        let samples = store.history[account.id] ?? [:]
        print("    history 5h=\(samples["5h"]?.count ?? 0) week=\(samples["week"]?.count ?? 0)")
    }
    exit(0)
}

// `VibeDeck --debug-disks`: mounted external volumes with the same parser the System tile uses.
if CommandLine.arguments.contains("--debug-disks") {
    ExternalDiskMonitor.shared.refreshSynchronously()
    for disk in ExternalDiskMonitor.shared.disks {
        print("\(disk.volumeName) [\(disk.bsdName)/\(disk.wholeDisk)] \(disk.model) \(disk.mediaLabel) \(disk.protocolName) "
              + "SMART=\(disk.smartStatus) used=\(String(format: "%.1f", disk.usedFraction * 100))% "
              + "free=\(String(format: "%.1f", Double(disk.freeBytes) / 1_000_000_000))GB total=\(String(format: "%.1f", Double(disk.totalBytes) / 1_000_000_000))GB mount=\(disk.mountPath)")
    }
    if ExternalDiskMonitor.shared.disks.isEmpty { print("no external volumes") }
    if !ExternalDiskMonitor.shared.error.isEmpty { print("error:", ExternalDiskMonitor.shared.error) }
    exit(0)
}

// `VibeDeck --debug-quota`：用真实账本打印每个额度窗口的「已用 / 满额」估算，排查估算为什么缺失或不稳。
if CommandLine.arguments.contains("--debug-quota") {
    _ = NSApplication.shared
    UsageHistory.shared.start()
    var waited = 0.0
    while (UsageHistory.shared.snapshot().capturedAt == 0 || UsageHistory.shared.snapshot().isScanning) && waited < 400 {
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.5)); waited += 0.5
    }
    let history = UsageHistory.shared.snapshot()
    let store = AccountCycleStore(path: FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".config/vibedeck/account-cycles.json").path)
    let evidence = store.perSourceObservations
    let now = Date().timeIntervalSince1970
    let points = history.accountUsage.points
    func money(_ values: [String: Double], digits: Int) -> String {
        values.keys.sorted().map { key in key + " " + String(format: "%.\(digits)f", values[key]!) }.joined(separator: " + ")
    }
    func report(_ label: String, _ quotas: [AccountQuotaObservation], coverage: TimeInterval?,
                points cardPoints: [AccountUsagePoint]) {
        let started = Date()
        let values = AccountUsage.windowValues(quotas: quotas, points: cardPoints, coverageStart: coverage,
                                               alreadyDeduplicated: true, now: now)
        let elapsed = Int(Date().timeIntervalSince(started) * 1000)
        defer { print("     · \(cardPoints.count) points, \(elapsed) ms") }
        for value in values.values.sorted(by: { ($0.pool, $0.window) < ($1.pool, $1.window) }) {
            let consumed = value.consumedByCurrency.isEmpty ? "—" : money(value.consumedByCurrency, digits: 2)
            let capacity = value.hasCapacity ? money(value.capacityByCurrency, digits: 0) : "—"
            let planes = value.consumedByOrigin.keys.sorted().map { $0 + " " + money(value.consumedByOrigin[$0] ?? [:], digits: 2) }.joined(separator: " + ")
            print("  \(label) · \(value.pool)/\(value.window): used \(String(format: "%.0f", value.usedPercent))%"
                  + " · consumed \(consumed) (\(value.consumedRequests) req, \(value.unpricedRequests) unpriced)"
                  + "\(planes.isEmpty ? "" : " [" + planes + "]") · full \(capacity) via \(value.basis.isEmpty ? "—" : value.basis)"
                  + " [\(value.origin), samples \(value.samples)], covered \(value.covered)")
        }
    }
    var identities: [String: AccountIdentity] = [:]
    for q in evidence { if let account = q.account { identities[account.key] = account } }
    print("== per account (\(evidence.count) per-source observations, \(points.count) ledger points)")
    for account in identities.values.sorted(by: { $0.key < $1.key }) {
        let quotas = evidence.filter { $0.account == account }
        let sources = Set(quotas.map(\.source))
        let relevant = points.filter { $0.account == account || ($0.account == nil && sources.contains($0.source)) }
        report(String(account.accountID.suffix(8)), quotas,
               coverage: history.accountUsage.coverageStartByAccount[account.key], points: relevant)
    }
    print("== anonymous (plan) pools")
    let anonymous = evidence.filter { $0.account == nil }
    let anonymousPoints = points.filter { $0.account == nil }
    for pool in Set(anonymous.map(\.pool)).sorted() {
        let quotas = anonymous.filter { $0.pool == pool }
        let relevant = anonymousPoints.filter { $0.pool == pool || UsageHistory.cli(of: $0.source).lowercased() == pool }
        report(pool, quotas, coverage: nil, points: relevant)
    }
    print("== ledger points by source (all time / today)")
    let bySource = Dictionary(grouping: points, by: \.source)
    for (source, rows) in bySource.sorted(by: { $0.key < $1.key }) {
        let todayRows = rows.filter { $0.timestamp >= now - 86400 }
        print("  \(source): \(rows.count) / \(todayRows.count)  account=nil \(rows.filter { $0.account == nil }.count)")
    }
    print("== account groups")
    for group in history.accountUsage.groups {
        let sources = group.bySource.keys.sorted().joined(separator: ", ")
        print("  \(group.account?.provider ?? "-")|\(group.account?.accountID.suffix(8) ?? "-"): "
              + "\(group.totals.requests) req · \(group.totals.usage.tokenTotal) tok · sources [\(sources)]")
    }
    print("== today points per source by account")
    let todayStart0 = Calendar.current.startOfDay(for: Date(timeIntervalSince1970: now)).timeIntervalSince1970
    for (source, rows) in Dictionary(grouping: points.filter { $0.timestamp >= todayStart0 }, by: \.source).sorted(by: { $0.key < $1.key }) {
        let byAccount = Dictionary(grouping: rows, by: { $0.account.map { $0.provider + "|" + $0.accountID.suffix(8) } ?? "nil" })
        let parts = byAccount.sorted { $0.key < $1.key }.map { "\($0.key)=$0.value.count".replacingOccurrences(of: "$0.value.count", with: String($0.value.count)) }
        print("  \(source): \(parts.joined(separator: " · "))")
    }
    let todayStart = todayStart0
    print("== today by source/pool, all points (window-independent)")
    for account in identities.values.sorted(by: { $0.key < $1.key }) {
        let todayPoints = points.filter { $0.timestamp >= todayStart && ($0.account == account) }
        let grouped = Dictionary(grouping: todayPoints, by: { "\($0.source) | \($0.pool) | \($0.origin)" })
        for (groupKey, group) in grouped.sorted(by: { $0.key < $1.key }) {
            let usd = group.reduce(0.0) { $0 + ($1.equivalentCostByCurrency["USD"] ?? 0) }
            let cny = group.reduce(0.0) { $0 + ($1.equivalentCostByCurrency["CNY"] ?? 0) }
            print("  \(String(account.accountID.suffix(8))) \(groupKey): \(group.count) pts, USD \(String(format: "%.2f", usd))"
                  + (cny > 0 ? " CNY \(String(format: "%.2f", cny))" : ""))
        }
    }
    print("== today unassigned/other points by source/pool")
    let orphanToday = points.filter { $0.timestamp >= todayStart && $0.account == nil }
    for (groupKey, group) in Dictionary(grouping: orphanToday, by: { "\($0.source) | \($0.pool)" }).sorted(by: { $0.key < $1.key }) {
        let usd = group.reduce(0.0) { $0 + ($1.equivalentCostByCurrency["USD"] ?? 0) }
        print("  anon \(groupKey): \(group.count) pts, USD \(String(format: "%.2f", usd))")
    }
    print("== coverage markers:", history.accountUsage.coverageStartByAccount.mapValues { Int(now - $0) })
    exit(0)
}

// `VibeDeck --render-panel <目录>`：不开菜单，把各页面板渲染成 PNG（深色 / 浅色各一套），给 README 截图和界面检查用。
// `VibeDeck --render-pet <dir>`: every pup pose at 8×, for reviewing the menu-bar artwork.
if let i = CommandLine.arguments.firstIndex(of: "--render-pet") {
    let dir = CommandLine.arguments.count > i + 1 ? CommandLine.arguments[i + 1] : "."
    try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
    let poses: [(String, MenuBarPet.Pose, Bool, String?)] = [("run0", .run(0), false, nil), ("run1", .run(1), false, nil), ("run2", .run(2), false, nil),
        ("run3", .run(3), false, nil), ("sit", .sit, false, nil), ("blink", .blink, false, nil), ("alert", .sit, true, nil), ("tight", .run(1), false, "14%")]
    for (name, pose, alert, label) in poses {
        let image = MenuBarPet.image(pose: pose, alert: alert, label: label)
        let scale: CGFloat = 8
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(image.size.width * scale), pixelsHigh: Int(image.size.height * scale),
                                   bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        rep.size = image.size
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        NSColor.white.setFill(); NSRect(origin: .zero, size: image.size).fill()
        image.draw(in: NSRect(origin: .zero, size: image.size))
        NSGraphicsContext.restoreGraphicsState()
        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: "\(dir)/pet-\(name).png"))
    }
    print("pet poses → \(dir)")
    exit(0)
}

// `VibeDeck --render-icon <png>`: the 1024 px app icon — the sitting pup, white on the brand gradient.
if let i = CommandLine.arguments.firstIndex(of: "--render-icon") {
    let path = CommandLine.arguments.count > i + 1 ? CommandLine.arguments[i + 1] : "AppIcon_1024.png"
    let side = 1024
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: side, pixelsHigh: side, bitsPerSample: 8, samplesPerPixel: 4,
                               hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    // macOS icon grid: 824 pt body inset 100 pt, continuous-looking corner.
    let body = NSRect(x: 100, y: 100, width: 824, height: 824)
    let shape = NSBezierPath(roundedRect: body, xRadius: 186, yRadius: 186)
    NSGraphicsContext.saveGraphicsState()
    let shadow = NSShadow(); shadow.shadowColor = NSColor.black.withAlphaComponent(0.28)
    shadow.shadowBlurRadius = 28; shadow.shadowOffset = NSSize(width: 0, height: -12); shadow.set()
    NSColor.black.setFill(); shape.fill()
    NSGraphicsContext.restoreGraphicsState()
    NSGradient(colors: [NSColor(red: 0.55, green: 0.38, blue: 1.0, alpha: 1), NSColor(red: 0.24, green: 0.56, blue: 1.0, alpha: 1)])!
        .draw(in: shape, angle: -60)
    // A soft glass highlight across the top.
    NSGraphicsContext.saveGraphicsState()
    shape.addClip()
    NSGradient(colors: [NSColor.white.withAlphaComponent(0.26), NSColor.white.withAlphaComponent(0)])!
        .draw(in: NSRect(x: body.minX, y: body.midY, width: body.width, height: body.height / 2), angle: -90)
    NSGraphicsContext.restoreGraphicsState()
    // The pup, tinted white, with a little ground shadow.
    let pet = MenuBarPet.image(pose: .sit, alert: false, label: nil)
    let tinted = NSImage(size: pet.size, flipped: false) { rect in
        pet.draw(in: rect)
        NSColor.white.set(); rect.fill(using: .sourceAtop)
        return true
    }
    NSColor.black.withAlphaComponent(0.16).setFill()
    NSBezierPath(ovalIn: NSRect(x: 300, y: 222, width: 440, height: 46)).fill()
    let petRect = NSRect(x: 512 - 290, y: 236, width: 580, height: 580 * pet.size.height / pet.size.width)
    tinted.draw(in: petRect)
    NSGraphicsContext.restoreGraphicsState()
    try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
    print("icon → \(path)")
    exit(0)
}

if let i = CommandLine.arguments.firstIndex(of: "--render-panel") {
    let dir = CommandLine.arguments.count > i + 1 ? CommandLine.arguments[i + 1] : "."
    _ = NSApplication.shared
    NetworkScanner.shared.start()
    SystemMonitor.shared.start()
    ExternalDiskMonitor.shared.refreshSynchronously()
    SystemMonitor.shared.setVisible(true)
    var report = ProcessScanner.shared.scan(refreshRemote: false)
    if CommandLine.arguments.contains("--live-devices") {
        let discovered = DispatchSemaphore(value: 0)
        RemoteCollector.refreshDiscoveryIfDue(force: true) { discovered.signal() }
        _ = discovered.wait(timeout: .now() + 6)
        report.remoteHosts = RemoteCollector.devices()
        for host in RemoteCollector.hosts() {
            let attempted = Date().timeIntervalSince1970
            switch RemoteCollector.pullQuotas(host: host) {
            case .success(let rows):
                report.remoteLLMs[host] = rows
                report.remoteDeviceStatus[host] = RemoteDeviceStatus(lastSuccess: Date().timeIntervalSince1970, lastAttempt: attempted)
            case .failure(let error):
                report.remoteDeviceStatus[host] = RemoteDeviceStatus(lastAttempt: attempted, error: error.message)
            }
        }
    }
    UsageHistory.shared.start()
    VM2APIQuotaStore.shared.refreshIfNeeded(force: true)
    var vmWait = 0.0
    while VM2APIQuotaStore.shared.snapshot.attemptedAt == 0 && vmWait < 25 {
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.2)); vmWait += 0.2
    }
    let liveDevices = CommandLine.arguments.contains("--live-devices")
    var waited = 0.0
    while (UsageHistory.shared.snapshot().capturedAt == 0 || (liveDevices && UsageHistory.shared.snapshot().isScanning) || NetworkScanner.shared.snapshot().capturedAt == 0) && waited < 300 {
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.5))
        waited += 0.5
    }
    guard UsageHistory.shared.snapshot().capturedAt > 0, !liveDevices || !UsageHistory.shared.snapshot().isScanning else {
        print("Panel rendering timed out waiting for complete device history")
        exit(1)
    }
    NerfDetector.shared.refreshNow(history: UsageHistory.shared.snapshot())
    let savedArguments = UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)
    let pages: [(name: String, tab: Int, drill: String?)] = [("subscription", 0, nil), ("vm2api", 0, DashboardView.vm2apiPage),
                                                             ("api", 1, nil), ("stats", 2, nil),
                                                             ("network", 3, nil), ("system", 4, nil), ("health", 0, DashboardView.healthPage),
                                                             ("prices", 0, DashboardView.pricesPage), ("settings", 0, DashboardView.settingsPage),
                                                             ("devices", 0, DashboardView.devicesPage)]
        + AccountPresentation.cards(usage: UsageHistory.shared.snapshot().accountUsage, quotas: AccountUsage.quotaObservations(report: report),
                                    now: Date().timeIntervalSince1970)
            .filter { $0.account != nil }.prefix(2).enumerated().map { ("account\($0.offset)", 0, "account:" + $0.element.id) }
    try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
    for dark in [true, false] {
        for page in pages {
            var arguments = savedArguments
            arguments["vg.tab"] = page.tab
            if let index = CommandLine.arguments.firstIndex(of: "--render-device"), CommandLine.arguments.count > index + 1 {
                arguments["vg.device"] = CommandLine.arguments[index + 1]
            }
            UserDefaults.standard.setVolatileDomain(arguments, forName: UserDefaults.argumentDomain)
            let body = DashboardView(report: report, settings: PanelSettings(fontScale: Double(UITheme.fontScale)), actions: PanelActions(), preload: true, drill: page.drill)
                .renderBody
                .background(dark ? Color(red: 0.14, green: 0.14, blue: 0.15) : Color(red: 0.95, green: 0.95, blue: 0.96))
                .environment(\.colorScheme, dark ? .dark : .light)
            MainActor.assumeIsolated {
                // NSHostingView 离屏绘制：ImageRenderer 画不出分段 Picker / 按钮这类 AppKit 控件（会变成黄底禁止符号）
                let started = CFAbsoluteTimeGetCurrent()
                let host = NSHostingView(rootView: body)
                host.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
                let size = host.fittingSize
                // Opening the panel builds this same tree; the first-layout cost is what the user waits for.
                FileHandle.standardError.write(Data(String(format: "render %@ %@: %.0f ms\n", page.name, dark ? "dark" : "light",
                                                           (CFAbsoluteTimeGetCurrent() - started) * 1000).utf8))
                host.frame = NSRect(origin: .zero, size: size)
                let win = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
                win.contentView = host
                host.layoutSubtreeIfNeeded()
                RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.3))
                if let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
                    host.cacheDisplay(in: host.bounds, to: rep)
                    if let png = rep.representation(using: .png, properties: [:]) {
                        try? png.write(to: URL(fileURLWithPath: "\(dir)/panel-\(page.name)-\(dark ? "dark" : "light").png"))
                    }
                }
            }
        }
    }
    UserDefaults.standard.setVolatileDomain(savedArguments, forName: UserDefaults.argumentDomain)
    let h = UsageHistory.shared.snapshot()
    for (source, cost) in h.costBySource.sorted(by: { $0.key < $1.key }) { print("  \(source): \(Fmt.money(cost)) · \(h.totals[source].map { Fmt.tokens($0.tokenTotal) } ?? "-")") }
    if let f = h.forecast { print("  预测：今天 \(f.todaySoFar) → \(f.todayProjected)；本月 \(f.monthSoFar) → \(f.monthProjected)") }
    let month = UsageHistory.dayKey(timestamp: Date().timeIntervalSince1970).prefix(7)
    print("  本月逐日：" + h.dailyCost.filter { $0.key.hasPrefix(month) }.sorted { $0.key < $1.key }.map { "\($0.key.suffix(2))=\(Int($0.value))" }.joined(separator: " "))
    print("已渲染到 \(dir)")
    exit(0)
}

// `VibeDeck --selftest`：不起 UI，校验纯函数 + 打印一次完整扫描结果（档位/额度/Token 去重后数据）
if CommandLine.arguments.contains("--selftest") {
    // Bot alerts (hud-alerts.json v1): expiry, ack by id / dedup_key, urgent-first order, 20-item cap, sticky window.
    do {
        let now: TimeInterval = 1_800_000_000
        func item(_ id: String, _ pri: String, created: TimeInterval, expires: TimeInterval? = nil, dedup: String? = nil) -> [String: Any] {
            var d: [String: Any] = ["id": id, "dedup_key": dedup ?? id, "source": "hajimi", "source_label": "哈吉米", "priority": pri,
                                    "badge": "DSE需拍板啊啊啊啊", "title": "T\(id)", "body": "B\(id)", "created_at": created,
                                    "sticky_pill_sec": 45, "target": ["kind": "orca_item", "bot": "hajimi", "item_id": "7", "worktree_id": "wt-1"]]
            if let expires { d["expires_at"] = expires }
            return d
        }
        var items: [[String: Any]] = [
            item("a", "normal", created: now - 10),
            item("b", "urgent", created: now - 20),
            item("gone", "urgent", created: now - 30, expires: now - 1),
            item("acked", "urgent", created: now - 40),
            item("ackdedup", "normal", created: now - 50, dedup: "k-dup"),
        ]
        for i in 0..<30 { items.append(item("n\(i)", "normal", created: now - 100 - Double(i))) }
        let alerts = try! JSONSerialization.data(withJSONObject: ["version": 1, "updated_at": now, "items": items])
        let ack = try! JSONSerialization.data(withJSONObject: ["version": 1, "items": [
            ["id": "acked", "acked_at": now - 5], ["dedup_key": "k-dup", "acked_at": now - 5]]])
        let parsed = OrcaMonitor.parseBotAlerts(alertsData: alerts, ackData: ack, now: now)
        precondition(parsed.count == OrcaMonitor.maxBotAlerts, "bot alerts capped at 20")
        precondition(parsed.first?.id == "bot:b" && parsed.first?.isUrgentBotAlert == true, "urgent bot alert sorts first")
        precondition(!parsed.contains { $0.id == "bot:gone" || $0.id == "bot:acked" || $0.id == "bot:ackdedup" }, "expired / acked hidden")
        precondition(parsed.first?.botAlert?.badge.count == 8, "badge trimmed to 8 chars")
        precondition(parsed.first?.botAlert?.isSticky(at: now) == true && parsed.first?.botAlert?.isSticky(at: now + 60) == false)
        precondition(parsed.first?.worktreeId == "wt-1" && parsed.first?.botAlert?.target.itemId == "7")
        // An alert re-sent after an ack (newer created_at) shows again.
        let ackOld = try! JSONSerialization.data(withJSONObject: ["items": [["id": "b", "acked_at": now - 500]]])
        precondition(OrcaMonitor.parseBotAlerts(alertsData: alerts, ackData: ackOld, now: now).contains { $0.id == "bot:b" })
        // Resend 0.2 s after 「已读」 (same dedup_key, new id, newer created_at) must show; the old `created - 1` slack hid it.
        let resend = try! JSONSerialization.data(withJSONObject: ["version": 1, "items": [
            item("re2", "urgent", created: now, dedup: "k-re"), item("same", "urgent", created: now - 3, dedup: "k-same")]])
        let ackRe = try! JSONSerialization.data(withJSONObject: ["items": [
            ["id": "re1", "dedup_key": "k-re", "acked_at": now - 0.2], ["id": "same", "dedup_key": "k-same", "acked_at": now - 3]]])
        let reParsed = OrcaMonitor.parseBotAlerts(alertsData: resend, ackData: ackRe, now: now)
        precondition(reParsed.contains { $0.id == "bot:re2" }, "resend right after an ack of the same key is visible")
        precondition(!reParsed.contains { $0.id == "bot:same" }, "ack at exactly created_at hides that alert")
        var snap = OrcaSnapshot()
        snap.pending = [OrcaPendingItem(id: "inbox:1", kind: .inbox, title: "q", subtitle: "", preview: "", updatedAt: now)]
        let merged = OrcaMonitor.withBotAlerts(snap, alerts: parsed, now: now)
        precondition(merged.pending.first?.id == "bot:b" && merged.pending[1].id == "inbox:1", "urgent bot alerts above Orca items")
        precondition(merged.urgentBotAlerts.count == 1 && merged.orcaUrgentPending.count == 1)
        precondition(OrcaMonitor.parseBotAlerts(alertsData: Data("{bad".utf8), ackData: nil, now: now).isEmpty)
        // 「已读」 on A, resend B (cooldown 0) lands before the delayed ack write: the ack is bound to A's created_at,
        // so its later write time must not hide B (same dedup_key, newer version).
        let delayed = try! JSONSerialization.data(withJSONObject: ["version": 1, "items": [
            item("vB", "urgent", created: now - 1, dedup: "k-late")]])
        let lateAck = try! JSONSerialization.data(withJSONObject: ["items": [
            OrcaMonitor.botAlertAckEntry(rawID: "vA", dedupKey: "k-late", alertCreatedAt: now - 2, ackedAt: now)]])
        precondition(OrcaMonitor.parseBotAlerts(alertsData: delayed, ackData: lateAck, now: now).contains { $0.id == "bot:vB" },
                     "late ack write is bound to the clicked version and never hides a newer resend")
        let onlyA = try! JSONSerialization.data(withJSONObject: ["version": 1, "items": [
            item("vA", "urgent", created: now - 2, dedup: "k-late")]])
        precondition(OrcaMonitor.parseBotAlerts(alertsData: onlyA, ackData: lateAck, now: now).isEmpty, "the clicked version stays acked")

        // v2 BotAlertInfo metadata (`kind`, `project`, `options`, `sound`, `file_path`, sticky <= 0)
        let v2Item: [String: Any] = [
            "id": "v2-d", "dedup_key": "k-v2", "source": "agy", "source_label": "AGY",
            "priority": "urgent", "kind": "discuss", "project": "DiagRTL",
            "badge": "需要讨论", "title": "Need decision", "body": "Choose A or B",
            "options": ["Option A", "Option B"], "sound": "discuss",
            "file_path": "/Volumes/remote/project/.agy_ops/HANDOFF_DiagRTL.md",
            "created_at": now - 5, "sticky_pill_sec": 0,
            "target": ["kind": "terminal_handle", "terminal_handle": "term-9"]
        ]
        let v2Data = try! JSONSerialization.data(withJSONObject: ["version": 1, "items": [v2Item]])
        let v2Parsed = OrcaMonitor.parseBotAlerts(alertsData: v2Data, ackData: nil, now: now)
        precondition(v2Parsed.count == 1)
        let v2Info = v2Parsed[0].botAlert!
        precondition(v2Info.kind == "discuss" && v2Info.project == "DiagRTL" && v2Info.options == ["Option A", "Option B"])
        precondition(v2Info.sound == "discuss" && v2Info.filePath == "/Volumes/remote/project/.agy_ops/HANDOFF_DiagRTL.md")
        precondition(v2Info.isSticky(at: now + 99999) == true, "sticky_pill_sec <= 0 stays sticky until handled")
        precondition(v2Info.target.terminalHandle == "term-9")
    }
    // AgentStatusItem (hud-status.json): expiry and dead Mac PID filtering.
    do {
        let now: TimeInterval = 1_800_000_000
        let statusObj: [String: Any] = [
            "version": 1, "updated_at": now,
            "items": [
                ["id": "live-mac", "project": "DSE-RSI", "lane": "fe", "state": "running", "summary": "coding", "host": "mac", "pid": 123, "updated_at": now - 10, "expires_at": now + 300],
                ["id": "dead-mac", "project": "DSE-RSI", "lane": "old", "state": "running", "summary": "gone", "host": "mac", "pid": 999, "updated_at": now - 10, "expires_at": now + 300],
                ["id": "exp-wsl", "project": "SpliceKV", "lane": "eval", "state": "running", "summary": "stale", "host": "wsl", "updated_at": now - 500, "expires_at": now - 1],
                ["id": "live-wsl", "project": "SpliceKV", "lane": "sim", "state": "waiting", "summary": "done", "host": "wsl", "updated_at": now - 5, "expires_at": now + 300],
            ]
        ]
        let data = try! JSONSerialization.data(withJSONObject: statusObj)
        let parsed = OrcaMonitor.parseAgentStatuses(data: data, now: now, isPIDAlive: { $0 == 123 })
        precondition(parsed.map(\.id) == ["live-wsl", "live-mac"], "only live mac and non-expired wsl statuses survive sorted newest-first")
    }
    // NotchAttentionEngine: initial seed silence, priority cues, mode filtering, >=30s session done/alert, snooze wake, cooldown.
    do {
        let engine = NotchAttentionEngine(doneCooldown: 15, urgentCooldown: 3)
        let t0: TimeInterval = 1_800_000_000
        func botPending(_ id: String, kind: String, sound: String, urgent: Bool = true, updatedAt: TimeInterval) -> OrcaPendingItem {
            let info = BotAlertInfo(
                dedupKey: id, source: "agy", sourceLabel: "AGY", urgent: urgent,
                badge: id, createdAt: updatedAt, expiresAt: nil, stickyPillSec: 45,
                target: BotAlertTarget(), kind: kind, project: "DSE-RSI",
                options: [], sound: sound, filePath: nil
            )
            return OrcaPendingItem(id: "bot:\(id)", kind: .botAlert, title: id, subtitle: "", preview: "", updatedAt: updatedAt, botAlert: info)
        }
        func makeTask(_ id: String, _ title: String, _ startedAt: TimeInterval) -> MonitoredTask {
            MonitoredTask(
                id: id, host: .mac, hostLabel: "Mac", source: .agyJob, status: .running,
                project: "DSE-RSI", title: title, agentOrModel: "agy", phaseText: "run", logTail: "",
                startedAt: startedAt, lastActivityAt: t0, pid: nil, rssMB: nil, cwd: nil, logPath: nil,
                terminalHandle: nil, worktreeId: nil, paneKey: nil, environment: nil, commandPreview: nil
            )
        }
        let seedTask = makeTask("job:long", "long", t0 - 5)
        let shortTask = makeTask("job:short", "short", t0 - 2)
        var s0 = OrcaSnapshot()
        s0.updatedAt = t0
        s0.tasks = [seedTask, shortTask]
        s0.pending = [botPending("pre", kind: "discuss", sound: "discuss", updatedAt: t0)]
        precondition(engine.evaluate(snapshot: s0, now: t0, mode: .all, minSessionSec: 30) == nil, "initial seed never chimes")

        // New discuss alert + snoozed alert ignored
        let d1 = botPending("d1", kind: "discuss", sound: "discuss", updatedAt: t0 + 5)
        let snoozedA = botPending("snz", kind: "blocked", sound: "alert", updatedAt: t0 + 5)
        s0.updatedAt = t0 + 5
        s0.pending.append(contentsOf: [d1, snoozedA])
        let ev1 = engine.evaluate(snapshot: s0, now: t0 + 5, mode: .all, minSessionSec: 30, snoozedIDs: ["bot:snz"])
        precondition(ev1?.cue == .discuss && ev1?.alertID == "bot:d1")

        // Cooldown blocks another discuss within 3s while snz remains snoozed
        let d2 = botPending("d2", kind: "discuss", sound: "discuss", updatedAt: t0 + 6)
        s0.pending.append(d2)
        precondition(engine.evaluate(snapshot: s0, now: t0 + 6, mode: .all, minSessionSec: 30, snoozedIDs: ["bot:snz"]) == nil, "urgent cooldown blocks repeat discuss")

        // Short task (<30s) exiting running does NOT chime
        s0.tasks = [seedTask]
        var endedShort = shortTask; endedShort.status = .done
        s0.recentTasks = [endedShort]
        precondition(engine.evaluate(snapshot: s0, now: t0 + 10, mode: .all, minSessionSec: 30, snoozedIDs: ["bot:snz"]) == nil, "<30s session exits silently")

        // Long task (>=30s) exiting running -> done chimes in .all, suppressed in .importantOnly
        s0.tasks = []
        var endedLong = seedTask; endedLong.status = .done
        s0.recentTasks = [endedLong]
        precondition(engine.evaluate(snapshot: s0, now: t0 + 35, mode: .importantOnly, minSessionSec: 30, snoozedIDs: ["bot:snz"]) == nil, "importantOnly suppresses done cue")
        // Re-test done cue on fresh engine in .all mode
        let engine2 = NotchAttentionEngine()
        var sSeed = OrcaSnapshot(); sSeed.updatedAt = t0; sSeed.tasks = [seedTask]
        _ = engine2.evaluate(snapshot: sSeed, now: t0, mode: .all, minSessionSec: 30)
        var sEnd = OrcaSnapshot(); sEnd.updatedAt = t0 + 35; sEnd.recentTasks = [endedLong]
        let evDone = engine2.evaluate(snapshot: sEnd, now: t0 + 35, mode: .all, minSessionSec: 30)
        precondition(evDone?.cue == .done, ">=30s session exit chimes .done in .all")
        let evWake = engine2.evaluateSnoozeWake(item: snoozedA, now: t0 + 900, mode: .importantOnly)
        precondition(evWake?.cue == .alert && engine2.evaluateSnoozeWake(item: snoozedA, now: t0 + 905, mode: .muted) == nil)
    }
    // Stale trusted-observation trap + Magpie live quota parser.
    do {
        let now: TimeInterval = 1_800_000_000
        let acct = AccountIdentity(provider: "openai", accountID: "acct-codex-1")!
        let oldTrusted = AccountQuotaObservation(
            account: acct, source: "Codex", provider: "openai", pool: "codex", window: "week",
            startedAt: now - 604800, resetAt: now + 178000, capturedAt: now - 400_000,
            usedPercent: 5, trusted: true
        )
        let freshUntrusted = AccountQuotaObservation(
            account: acct, source: "Codex", provider: "openai", pool: "codex", window: "week",
            startedAt: now - 604800, resetAt: now + 488000, capturedAt: now - 1000,
            usedPercent: 21, trusted: false
        )
        precondition(AccountUsage.isPreferredObservation(freshUntrusted, over: oldTrusted), "newer capturedAt beats stale trusted=true")
        let card = AccountPresentation(id: acct.key, account: acct, usage: nil, quotas: [oldTrusted, freshUntrusted])
        precondition(card.currentQuotas(at: now).first?.usedPercent == 21, "currentQuotas shows newest 21%, not 5%")
        // Tie-breaker when capturedAt is equal: trusted=true wins
        var sameTimeTrusted = freshUntrusted; sameTimeTrusted.trusted = true; sameTimeTrusted.usedPercent = 22
        precondition(AccountUsage.isPreferredObservation(sameTimeTrusted, over: freshUntrusted), "equal capturedAt still prefers trusted=true")

        let magpieFixture: [String: Any] = [
            "codex/a": ["at": "2027-01-19T05:14:00Z", "quota": ["provider": "codex", "plan": "pro", "readAt": "2027-01-19T05:14:00Z", "windows": [["name": "7 days", "used": 21.0, "resetsAt": "2027-01-25T05:00:00Z"]]]],
            "vm2api-quota/bad": ["at": "2027-01-19T05:14:00Z", "quota": ["provider": "vm2api-quota", "windows": [["name": "Codex 7 days", "used": 99.0, "resetsAt": "2027-01-25T05:00:00Z"]]]],
            "grok/a": ["at": "2027-01-19T05:14:00Z", "quota": ["provider": "grok", "windows": [["name": "7 days", "used": 25.0, "resetsAt": "2027-01-25T05:00:00Z"]]]],
            "opendesign-plugin/1": ["at": "2027-01-19T05:14:00Z", "quota": ["provider": "opendesign-plugin", "plan": "Design Plan Go", "windows": [["name": "7 days", "used": 10.0, "resetsAt": "2027-01-25T05:00:00Z"], ["name": "5 hours", "used": 6.0, "resetsAt": "2027-01-20T05:00:00Z"]]]],
            "opendesign-plugin/2": ["at": "2027-01-19T05:14:00Z", "quota": ["provider": "opendesign-plugin", "plan": "Design Plan Go", "windows": [["name": "7 days", "used": 0.0, "resetsAt": "2027-01-25T06:00:00Z"], ["name": "5 hours", "used": 0.0, "resetsAt": "2027-01-20T05:00:00Z"]]]],
            "zhipu/old": ["at": "2026-11-06T00:00:00Z", "quota": ["provider": "zhipu", "windows": [["name": "7 days", "used": 99.0, "resetsAt": "2026-11-11T00:00:00Z"]]]],
            "zhipu/live": ["at": "2027-01-19T05:14:00Z", "quota": ["provider": "zhipu", "windows": [["name": "7 days", "used": 48.0, "resetsAt": "2027-01-25T05:00:00Z"]]]],
        ]
        let parsedMagpie = ProcessScanner.parseMagpieQuotas(magpieFixture, now: now)
        precondition(parsedMagpie.codex.weekly?.usedPct == 21 && parsedMagpie.codex.plan == "pro", "Magpie parses codex and excludes vm2api")
        precondition(parsedMagpie.grok.weekly?.usedPct == 25)
        precondition(parsedMagpie.openDesign.accountCount == 2 && parsedMagpie.openDesign.weekly?.usedPct == 5 && parsedMagpie.openDesign.fiveHour?.usedPct == 3)
        precondition(parsedMagpie.glm.weekly?.usedPct == 48, "expired zhipu window ignored")
    }
    OrcaMonitor.runPublishGateSelfTest()
    FanServiceSelfTest.run()
    FanThermostatSelfTest.run()
    // 风扇：Apple Silicon 是 native float，老 Intel 是 fpe2；目标转速必须夹在硬件范围内。
    precondition(FanSMC.keyCode("F0Ac") == 0x4630_4163)
    precondition(FanSMC.decodeRPM([0x00, 0x80, 0x89, 0x44], size: 4) == 1100)
    precondition(FanSMC.decodeRPM([0x0f, 0xa0], size: 2) == 1000)
    precondition(FanSMC.decodeRPM([0x00], size: 1) == nil)
    precondition(FanSMC.clampRPM(500, minimum: 1000, maximum: 4900) == 1000)
    precondition(FanSMC.clampRPM(2000, minimum: 1000, maximum: 4900) == 2000)
    precondition(FanSMC.clampRPM(6000, minimum: 1000, maximum: 4900) == 4900)
    // Quota samples keep the week (周额度满额估算需要长跨度) at three densities.
    do {
        let now: TimeInterval = 1_800_000_000
        let week = 7.0 * 24 * 3600
        let samples = stride(from: 0.0, through: week, by: 60).map { (t: now - week + $0, pct: 1) }
        let kept = ProcessScanner.downsample(samples, now: now)
        let dense = kept.filter { now - $0.t <= 6 * 3600 }
        let mid = kept.filter { now - $0.t > 6 * 3600 && now - $0.t <= 48 * 3600 }
        let old = kept.filter { now - $0.t > 48 * 3600 }
        precondition(kept.first?.t == samples.first?.t, "the baseline sample survives")
        precondition(dense.count >= 350 && dense.count <= 365, "1-minute samples in the last 6 hours")
        precondition(mid.count >= 250 && mid.count <= 255, "10-minute samples for 6–48 hours")
        precondition(old.count >= 115 && old.count <= 122, "1-hour samples for 2–7 days")
        precondition(kept.count < samples.count / 8, "layered retention keeps the file small")
    }
    // One stuck probe must not fake a 105° emergency; a genuinely hot CPU still reports its hottest core.
    precondition(SystemMonitor.robustMax([60, 62, 64, 111]) == 64)
    precondition(SystemMonitor.robustMax([100, 104, 106]) == 106)
    precondition(SystemMonitor.robustMax([]) == nil)
    // stat(2) probe: same shape the scan needs, without the xattr lookup.
    do {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("vg-fileprobe-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try! FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let file = root.appendingPathComponent("quota.json")
        try! Data("{}".utf8).write(to: file)
        let stamp = Date(timeIntervalSince1970: 1_700_000_123.25)
        try! FileManager.default.setAttributes([.modificationDate: stamp], ofItemAtPath: file.path)
        let probe = vgFileStat(file.path)
        precondition(probe?.size == 2)
        precondition(abs((probe?.mtime ?? 0) - stamp.timeIntervalSince1970) < 0.01)
        precondition(probe?.isDirectory == false)
        precondition(vgFileStat(root.path)?.isDirectory == true)
        precondition(vgFileStat(root.appendingPathComponent("missing").path) == nil)
    }

    // The native path must preserve memory_pressure's free-percentage semantics.
    do {
        let native = ProcessScanner.shared.memorySnapshot()
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/memory_pressure")
        let pipe = Pipe(); process.standardOutput = pipe
        try! process.run()
        let text = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        let line = text.components(separatedBy: "\n").first { $0.contains("System-wide memory free percentage:") }!
        let reference = Int(line.split(separator: ":").last!.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "%", with: ""))!
        precondition(abs(native.freePercentage - reference) <= 2, "Native and memory_pressure free% differ by more than 2 points")
        precondition(native.compressorGB >= 0 && native.swapUsedGB >= 0)
        print("Memory native/reference free%: \(native.freePercentage)/\(reference)")
    }

    // Slow-layer scheduling uses a monotonic clock, and opening the panel restores 8s freshness.
    precondition(ProcessScanner.slowScanDue(last: nil, now: 0, panelVisible: false))
    precondition(!ProcessScanner.slowScanDue(last: 100, now: 108, panelVisible: false))
    precondition(!ProcessScanner.slowScanDue(last: 100, now: 159.9, panelVisible: false))
    precondition(ProcessScanner.slowScanDue(last: 100, now: 160, panelVisible: false))
    precondition(ProcessScanner.slowScanDue(last: 100, now: 108, panelVisible: true))
    precondition(!ProcessScanner.slowScanDue(last: 100, now: 107.9, panelVisible: true))
    precondition(ProcessScanner.slowScanDue(last: 100, now: 101, panelVisible: false, force: true))
    // Directory-cache invalidation: unchanged roots, append, nested creation, expiry and cold files.
    do {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("vg-index-" + UUID().uuidString)
        let fm = FileManager.default
        try! fm.createDirectory(at: root.appendingPathComponent("nested"), withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let now = Date().timeIntervalSince1970
        let hot = root.appendingPathComponent("nested/hot.jsonl")
        let cold = root.appendingPathComponent("cold.jsonl")
        try! Data("a".utf8).write(to: hot); try! Data("old".utf8).write(to: cold)
        // Exercise subsecond timestamps in both discovery and the cached stat path.
        let precise = Date(timeIntervalSince1970: now.rounded(.down) + 0.3001792)
        try! fm.setAttributes([.modificationDate: precise], ofItemAtPath: hot.path)
        try! fm.setAttributes([.modificationDate: precise], ofItemAtPath: root.appendingPathComponent("nested").path)
        try! fm.setAttributes([.modificationDate: Date(timeIntervalSince1970: now-90000)], ofItemAtPath: cold.path)
        var index = ProcessScanner.RecentLogIndex()
        let first = index.snapshots(roots: [root.path], horizon: now-86400, now: now)
        precondition(first.count == 1 && index.enumerations == 1)
        precondition(index.snapshots(roots: [root.path], horizon: now-86400, now: now+1) == first && index.enumerations == 1)
        let handle = try! FileHandle(forWritingTo: hot); try! handle.seekToEnd(); try! handle.write(contentsOf: Data("append".utf8)); try! handle.close()
        let appended = index.snapshots(roots: [root.path], horizon: now-86400, now: now+2)
        precondition(appended.first!.size > first.first!.size && index.enumerations == 1)
        let next = root.appendingPathComponent("nested/new.jsonl")
        try! Data("new".utf8).write(to: next)
        // Explicit directory mtime avoids relying on filesystem timestamp resolution in the fixture.
        try! fm.setAttributes([.modificationDate: Date(timeIntervalSince1970: now+3)], ofItemAtPath: root.appendingPathComponent("nested").path)
        precondition(index.snapshots(roots: [root.path], horizon: now-86400, now: now+3).count == 2 && index.enumerations == 2)
        _ = index.snapshots(roots: [root.path], horizon: now-86400, now: now+123)
        precondition(index.enumerations == 3)
        try! fm.removeItem(at: next)
        precondition(index.snapshots(roots: [root.path], horizon: now-86400, now: now+124).count == 1 && index.enumerations == 4)
    }
    // Cached civil-day intervals preserve timezone and DST boundaries for out-of-order records.
    for zone in ["UTC", "America/New_York", "Asia/Shanghai", "Pacific/Apia"] {
        let timeZone = TimeZone(identifier: zone)!
        var days = UsageHistory.DayKeyCache(timeZone: timeZone)
        let starts: [TimeInterval] = [1_773_000_000, 1_793_400_000, 1_325_000_000]
        for base in starts {
            for step in stride(from: 180, through: -180, by: -1) {
                let timestamp = base + Double(step) * 1800
                precondition(days.key(timestamp) == UsageHistory.dayKey(timestamp: timestamp, timeZone: timeZone))
            }
        }
    }
    // Regression: compact reset labels preserve unknown/reset and boundary semantics.
    do {
        let clock: TimeInterval = 1_700_000_000
        precondition(QuotaPresentation.compactReset(to: nil, now: clock) == nil)
        precondition(QuotaPresentation.compactReset(to: .infinity, now: clock) == nil)
        precondition(QuotaPresentation.compactReset(to: clock + 60, now: .nan) == nil)
        precondition(QuotaPresentation.compactReset(to: clock, now: clock) == L("已重置", "Reset"))
        precondition(QuotaPresentation.compactReset(to: clock + 59, now: clock) == L("<1分", "<1m"))
        precondition(QuotaPresentation.compactReset(to: clock + 60, now: clock) == L("1分", "1m"))
        precondition(QuotaPresentation.compactReset(to: clock + 9540, now: clock) == L("2时39分", "2h39m"))
        precondition(QuotaPresentation.compactReset(to: clock + 86400, now: clock) == L("1天", "1d"))
        precondition(QuotaPresentation.compactReset(to: clock + 320400, now: clock) == L("3天17时", "3d17h"))
    }
    precondition(QuotaPresentation.usageLabel(100) == L("已用尽", "Exhausted"))
    precondition(QuotaPresentation.usageLabel(99) == L("即将用尽", "Near limit"))
    precondition(QuotaPresentation.usageLabel(20, predictedDepletion: true) == L("预计耗尽", "May run out"))
    do {
        let clock: TimeInterval = 1_700_000_000
        var fast = QuotaWindow(usedPct: 35, resetsAt: clock + 4 * 3600, capturedAt: clock, windowSeconds: 5 * 3600)
        fast.recentPctPerHour = 30
        fast.recentSpanMinutes = 20
        precondition(QuotaPresentation.usageLabel(fast, trusted: true, now: clock) == L("约 2时10分 耗尽", "Out in ~2h10m"))
        precondition(QuotaPresentation.usageLabel(fast, trusted: false, now: clock) == nil, "Disconnected or retained readings must not show a forecast")
        fast.capturedAt = clock - 601
        precondition(QuotaPresentation.usageLabel(fast, trusted: true, now: clock) == nil, "Old readings must not show a forecast")
        fast.capturedAt = clock + 61
        precondition(QuotaPresentation.usageLabel(fast, trusted: true, now: clock) == nil, "Future readings must not show a forecast")
        fast.capturedAt = nil
        precondition(QuotaPresentation.usageLabel(fast, trusted: true, now: clock) == nil)
        fast.capturedAt = clock
        fast.resetsAt = clock
        precondition(QuotaPresentation.usageLabel(fast, trusted: true, now: clock) == nil)

        var slow = QuotaWindow(usedPct: 40, resetsAt: clock + 3600, capturedAt: clock, windowSeconds: 5 * 3600)
        slow.recentPctPerHour = 24
        slow.recentSpanMinutes = 20
        precondition(QuotaPresentation.usageLabel(slow, trusted: true, now: clock) == L("重置时≈64%", "~64% at reset"))
        slow.usedPct = 86
        slow.recentPctPerHour = 2
        precondition(QuotaPresentation.usageLabel(slow, trusted: true, now: clock) == L("重置时≈88%", "~88% at reset"), "High usage without depletion still shows the reset projection")
        slow.usedPct = 10
        slow.recentPctPerHour = 0
        precondition(QuotaPresentation.usageLabel(slow, trusted: true, now: clock) == L("重置时≈13%", "~13% at reset"), "Window-average burn also supplies a forecast")
        slow.windowSeconds = 0
        precondition(QuotaPresentation.usageLabel(slow, trusted: true, now: clock) == nil, "Uncomputable burn preserves the original usage label")
        slow.windowSeconds = 5 * 3600
        slow.usedPct = 100
        precondition(QuotaPresentation.usageLabel(slow, trusted: true, now: clock) == nil, "Already exhausted readings preserve the exhausted label")
    }

    // Regression: quota warning thresholds and stale-sample forecast semantics.
    precondition(VGUsageLevel.evaluate(0) == .normal)
    precondition(VGUsageLevel.evaluate(59) == .normal)
    precondition(VGUsageLevel.evaluate(60) == .elevated)
    precondition(VGUsageLevel.evaluate(85) == .elevated)
    precondition(VGUsageLevel.evaluate(86) == .critical)
    precondition(VGUsageLevel.evaluate(100) == .critical)
    precondition(VGUsageLevel.evaluate(20, predictedDepletion: true) == .critical)
    do {
        let clock: TimeInterval = 1_700_000_000
        var fast = QuotaWindow(usedPct: 20, resetsAt: clock + 4 * 3600, capturedAt: clock, windowSeconds: 5 * 3600)
        fast.recentPctPerHour = 30
        fast.recentSpanMinutes = 20
        precondition(QuotaPresentation.predictedDepletion(fast, now: clock))
        fast.capturedAt = clock - 601
        precondition(!QuotaPresentation.predictedDepletion(fast, now: clock), "Old samples do not generate live warnings")
        fast.capturedAt = clock
        fast.resetsAt = clock
        precondition(!QuotaPresentation.predictedDepletion(fast, now: clock))
    }

    // App-only language changes update labels and formatting without changing system preferences.
    do {
        let defaults = UserDefaults.standard
        let original = defaults.volatileDomain(forName: UserDefaults.argumentDomain)
        defer { defaults.setVolatileDomain(original, forName: UserDefaults.argumentDomain) }
        func selectLanguage(_ value: String) {
            var arguments = original
            arguments[AppLanguage.defaultsKey] = value
            defaults.setVolatileDomain(arguments, forName: UserDefaults.argumentDomain)
        }
        selectLanguage("en")
        precondition(L("中文", "English") == "English" && formatTokens(10000) == "10K")
        precondition(UITheme.presets.first?.title == "Small")
        let englishAgo = UIFormat.ago(60)
        selectLanguage("zh-Hans")
        precondition(L("中文", "English") == "中文" && formatTokens(10000) == "1万")
        precondition(UITheme.presets.first?.title == "小" && UIFormat.ago(60) != englishAgo)
        selectLanguage("en")
        precondition(UITheme.presets.first?.title == "Small", "switching back must not retain cached labels")
        selectLanguage("unknown")
        precondition(AppLanguage.current == .system)
        precondition(AppLanguage.current.isChinese == (Locale.preferredLanguages.first?.hasPrefix("zh") == true))
    }

    // UI formatting and device priority must preserve the meaning of cached limits.
    do {
        precondition(formatTokens(999, chinese: false) == "999")
        precondition(formatTokens(1_000, chinese: false) == "1K")
        precondition(formatTokens(999_999, chinese: false) == "1M")
        precondition(formatTokens(1_000_000, chinese: false) == "1M")
        precondition(formatTokens(1_000_000_000, chinese: false) == "1B")
        precondition(formatTokens(9_999, chinese: true) == "9,999")
        precondition(formatTokens(10_000, chinese: true) == "1万")
        precondition(formatTokens(99_999_999, chinese: true) == "1亿")
        precondition(formatTokens(100_000_000, chinese: true) == "1亿")
        precondition(formatTokens(12_345, chinese: true) == "1.2万")
        precondition(formatTokens(12_345, chinese: false) == "12.3K")
        precondition(UIFormat.tier("个人 OAuth") == L("个人 OAuth", "Personal OAuth"))
        precondition(UIFormat.tier("Custom plan") == "Custom plan")
        precondition(UIFormat.metadata("角色") == L("角色", "Role"))
        precondition(UIFormat.metadata("Codex 会话记录") == L("Codex 会话记录", "Codex session logs"))
        precondition(UIFormat.metadata("Custom identifier") == "Custom identifier")
        let now: TimeInterval = 1_800_000_000
        precondition(UIFormat.countdown(to: nil, now: now) == nil)
        precondition(UIFormat.countdown(to: now - 1, now: now) == L("已重置", "Reset"))
        let duration = UIFormat.countdown(to: now + 3600, now: now)!
        precondition(!duration.contains("in ") && !duration.contains("后") && !duration.isEmpty)
        precondition(VG.heat(59) == .accentColor && VG.heat(60) == .orange && VG.heat(85) == .orange && VG.heat(86) == .red)
        let current = DetectedLLMRuntime(name: "Current", isRunning: true, tier: "Pro", detail: "",
                                        fiveHour: QuotaWindow(usedPct: 10, resetsAt: now + 3600, capturedAt: now - 60))
        let old = DetectedLLMRuntime(name: "Old", isRunning: true, tier: "Pro", detail: "",
                                    fiveHour: QuotaWindow(usedPct: 100, resetsAt: now + 3600, capturedAt: now - 601))
        let rank: (DetectedLLMRuntime) -> Int = { QuotaPresentation.priority($0, now: now) }
        precondition(rank(current) > rank(old))
        var secondary = current
        secondary.secondaryFiveHour = QuotaWindow(usedPct: 95, resetsAt: now + 3600, capturedAt: now - 60)
        precondition(rank(secondary) > rank(current))
        precondition(QuotaPresentation.primaryWindowIndex(secondary, now: now) == 1)
        precondition(QuotaPresentation.primaryWindowIndex(old, now: now) == nil)
        var mixed = current
        mixed.sevenDay = old.fiveHour
        precondition(QuotaPresentation.primaryWindowIndex(mixed, now: now) == 0)
        mixed.sevenDay = current.fiveHour
        precondition(QuotaPresentation.primaryWindowIndex(mixed, now: now) == 0)
        precondition(QuotaPresentation.primaryWindowIndex(secondary, status: RemoteDeviceStatus(lastSuccess: now, lastAttempt: now, error: "offline"), isRemote: true, now: now) == nil)
        precondition(QuotaPresentation.priority(secondary, status: RemoteDeviceStatus(lastSuccess: now, lastAttempt: now, error: "offline"), isRemote: true, now: now) < rank(current))
        precondition(QuotaPresentation.priority(secondary, status: nil, isRemote: true, now: now) < rank(current))
        var sharedAccount = current
        sharedAccount.quotaNote = "The same account may appear on several devices"
        precondition(!QuotaPresentation.isRetained(sharedAccount) && rank(sharedAccount) == rank(current))
        sharedAccount.quotaNote = L("未取得新额度，保留上次读数", "Quota missing; showing last reading")
        precondition(QuotaPresentation.isRetained(sharedAccount) && rank(sharedAccount) < rank(current))
        precondition(QuotaPresentation.primaryWindowIndex(sharedAccount, now: now) == nil)
        var expired = secondary
        expired.fiveHour = QuotaWindow(usedPct: 100, resetsAt: now, capturedAt: now - 60)
        expired.secondaryFiveHour = nil
        precondition(rank(expired) < rank(current))
        precondition(QuotaPresentation.primaryWindowIndex(expired, now: now) == nil)
        precondition(QuotaPresentation.ringFraction(usedPct: 0) == 0)
        precondition(QuotaPresentation.ringFraction(usedPct: 100) == 1)
        precondition(QuotaPresentation.ringFraction(usedPct: -1) == nil)
        precondition(QuotaPresentation.ringFraction(usedPct: 101) == nil)
        precondition(QuotaPresentation.displayable(current.fiveHour!, now: now))
        precondition(QuotaPresentation.displayable(old.fiveHour!, now: now))
        precondition(!QuotaPresentation.displayable(expired.fiveHour!, now: now))
        precondition(!QuotaPresentation.displayable(QuotaWindow(usedPct: 50), now: now))
        precondition(!QuotaPresentation.displayable(QuotaWindow(usedPct: 50, capturedAt: .infinity), now: now))
        precondition(QuotaPresentation.deviceColumns(scale: 0.85) == 2)
        precondition(QuotaPresentation.deviceColumns(scale: 1.3) == 1)
    }
    // Real find/stat output must remain parseable for paths containing spaces and quotes.
    do {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("vg-storage ' fixture-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let sessions = root.appendingPathComponent(".codex/sessions")
        try! FileManager.default.createDirectory(at: sessions, withIntermediateDirectories: true)
        let oldFile = sessions.appendingPathComponent("old ' file.bin")
        let newFile = sessions.appendingPathComponent("new file.bin")
        try! Data(repeating: 0x61, count: 2048).write(to: oldFile)
        try! Data(repeating: 0x62, count: 1024).write(to: newFile)
        let scanner = ProcessScanner(home: root.path)
        try! FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -Double(scanner.logRetentionDays + 1) * 86400)], ofItemAtPath: oldFile.path)
        let measured = scanner.measureDiskStatsForTesting()!
        let item = measured.items.first { $0.path == sessions.path }!
        precondition(item.files == 2 && item.oldFiles == 1)
        precondition(abs(item.totalMB - 3072.0 / 1_048_576) < 0.000001)
        precondition(abs(item.oldMB - 2048.0 / 1_048_576) < 0.000001)
    }
    // Herdr discovery validation, normalized quota parsing, stale/missing preservation.
    do {
        let devices = RemoteCollector.parseHerdrMachines("""
        [{"target":"fixture-ssh","label":"Research","enabled":true},
         {"target":"fixture-ssh","label":"Duplicate","enabled":true},
         {"target":"disabled","enabled":false},{"target":"invalid;echo","enabled":true},
         {"target":"not-a-bool","enabled":1}]
        """)
        precondition(devices?.count == 1 && devices?.first?.target == "fixture-ssh" && devices?.first?.label == "Research")
        precondition(RemoteCollector.parseHerdrMachines("{}") == nil)
        precondition(RemoteCollector.finiteNumber(true) == nil)
        precondition(RemoteCollector.finiteNumber(Double.infinity) == nil)
        precondition(RemoteCollector.parseQuotaWindow(["used_percentage": true]) == nil)
        precondition(RemoteCollector.parseQuotaWindow(["used_percentage": 101]) == nil)
        precondition(RemoteCollector.parseQuotaWindow(["used_percentage": 42, "resets_at": 1e300, "captured_at": 1e300])?.resetsAt == nil)
        let text = """
        {"__summary__":{"platforms":{"claude":{"tier":"Max","sessions":2,"captured_at":1700000000,"quota":{"five_hour":{"used_percentage":31.5,"resets_at":1700000300,"window_seconds":18000},"seven_day":{"used_percentage":false}}},"codex":{"sessions":0,"quota":{}},"grok":{"sessions":true,"note":"session_count_unavailable","quota":{"seven_day":{"used_percentage":0,"captured_at":1700000100}}},"agy":{"sessions":1,"quota":{"secondary_name":"3p","secondary_five_hour":{"used_percentage":75,"captured_at":1700000200}}}}}}
        {"__ok__":true}
        """
        let rows = RemoteCollector.parseQuotas(text)!
        precondition(rows.map { $0.name } == ["Claude", "Codex", "Grok", "Antigravity"])
        let claude = rows[0]
        precondition(claude.fiveHour?.usedPct == 32 && claude.fiveHour?.capturedAt == 1700000000)
        precondition(claude.fiveHour?.windowSeconds == 18000 && claude.fiveHour!.isExpired(now: 1800000000))
        precondition(claude.sevenDay == nil && claude.isRunning)
        precondition(!rows[1].hasQuota && rows[2].sevenDay?.usedPct == 0 && !rows[2].isRunning)
        precondition(rows[2].detail == L("会话数未知", "Sessions unknown"))
        precondition(rows[3].secondaryFiveHour?.capturedAt == 1700000200)
        precondition(RemoteCollector.parseQuotas(text.replacingOccurrences(of: "\"__ok__\":true", with: "\"__ok__\":false")) == nil)
        precondition(RemoteCollector.parseQuotas(text.replacingOccurrences(of: "\"__ok__\":true", with: "\"__ok__\":1")) == nil)
        let missing = DetectedLLMRuntime(name: "Claude", isRunning: false, tier: "", detail: "")
        let retained = ProcessScanner.retainingMissingQuotas([missing], previous: [claude])[0]
        precondition(retained.fiveHour == claude.fiveHour && !retained.isRunning && !retained.quotaNote.isEmpty)
        let omitted = ProcessScanner.retainingMissingQuotas([], previous: [claude])[0]
        precondition(omitted.fiveHour == claude.fiveHour && !omitted.isRunning)
        let realZero = DetectedLLMRuntime(name: "Claude", isRunning: false, tier: "", detail: "", fiveHour: QuotaWindow(usedPct: 0))
        precondition(ProcessScanner.retainingMissingQuotas([realZero], previous: [claude])[0].fiveHour?.usedPct == 0)
        let now: TimeInterval = 1800000000
        precondition(QuotaReadingState.evaluate(QuotaWindow(usedPct: 42, resetsAt: now + 3600, capturedAt: now - 60), now: now) == .current)
        precondition(QuotaReadingState.evaluate(QuotaWindow(usedPct: 42, capturedAt: now - 601), now: now) == .old)
        precondition(QuotaReadingState.evaluate(QuotaWindow(usedPct: 42, capturedAt: now - 600), now: now) == .current)
        precondition(QuotaReadingState.evaluate(QuotaWindow(usedPct: 42), now: now) == .undated)
        precondition(QuotaReadingState.evaluate(QuotaWindow(usedPct: 42, resetsAt: now, capturedAt: now - 60), now: now) == .reset)
        precondition(QuotaReadingState.evaluate(QuotaWindow(usedPct: 42, capturedAt: now + 61), now: now) == .old)
        precondition(QuotaReadingState.evaluate(QuotaWindow(usedPct: 42, capturedAt: now + 60), now: now) == .current)
        precondition(UsageHistory.remoteSourceNote(cli: "Claude", hasHistory: true, isRefreshing: false, failure: "offline")?.contains("offline") == true)
        precondition(UsageHistory.remoteSourceNote(cli: "Claude", hasHistory: false, isRefreshing: false, failure: "offline") != UsageHistory.remoteSourceNote(cli: "Claude", hasHistory: true, isRefreshing: false, failure: "offline"))
        precondition(UsageHistory.remoteSourceNote(cli: "Claude", hasHistory: true, isRefreshing: false, failure: nil) == nil)
        precondition(UsageHistory.remoteSourceNote(cli: "Claude", hasHistory: true, isRefreshing: true, failure: "offline")?.contains("offline") == false)

        // Antigravity (`agy`) quota parsing, multi-source merging, dual-pool PlanQuota cards, and SQLite step decoding
        let agyUsageJSON = """
        {"status":"SUCCESS","command":{"name":"usage","data":{"groups":[
          {"name":"Gemini Models","buckets":[
            {"id":"gemini-weekly","window":"weekly","remaining_fraction":0.937,"reset_time":"2026-11-24T14:19:50Z"},
            {"id":"gemini-5h","window":"5h","remaining_fraction":0.748,"reset_time":"2026-11-17T19:19:50Z"}
          ]},
          {"name":"Claude and GPT models","buckets":[
            {"id":"3p-weekly","window":"weekly","remaining_fraction":0.85,"reset_time":"2026-11-24T17:28:21Z"},
            {"id":"3p-5h","window":"5h","remaining_fraction":1.0,"reset_time":"2026-11-17T22:28:21Z"}
          ]}
        ]}}}
        """.data(using: .utf8)!
        let parsedPools = ProcessScanner.parseAgyUsageCommandOutput(agyUsageJSON, now: now)!
        precondition((parsedPools["gemini"]?["5h"]?["remaining_fraction"] as? Double) == 0.748)
        precondition((parsedPools["3p"]?["weekly"]?["remaining_fraction"] as? Double) == 0.85)
        let magpieFixture: [String: Any] = [
            "antigravity-bridge/api key": [
                "quota": [
                    "provider": "antigravity-bridge",
                    "readAt": "2026-11-18T02:22:02Z",
                    "windows": [
                        ["name": "Gemini · 5 hours", "used": 20.0, "resetsAt": "2026-11-18T07:00:00Z"],
                        ["name": "Claude & GPT · 7 days", "used": 42.5, "resetsAt": "2026-11-24T17:28:21Z"]
                    ]
                ]
            ]
        ]
        let mergedAgy = ProcessScanner.mergeAgyQuotaSources(
            poolSnapshots: [(["pools": parsedPools, "updated_at": now + 100], "agy /usage")],
            magpieRoot: magpieFixture,
            schedRoot: nil
        )
        precondition(mergedAgy.native5h?.usedPct == 25 && abs((mergedAgy.native5h?.rawUsedPercent ?? 0) - 25.2) < 0.01)
        precondition(mergedAgy.tpW?.usedPct == 15 && abs((mergedAgy.tpW?.rawUsedPercent ?? 0) - 15.0) < 0.01)
        let agyRuntime = DetectedLLMRuntime(
            name: "Gemini", isRunning: true, tier: "个人 OAuth", detail: "1 会话",
            fiveHour: mergedAgy.native5h, sevenDay: mergedAgy.nativeW,
            secondaryPoolName: "三方", secondaryFiveHour: mergedAgy.tp5h, secondarySevenDay: mergedAgy.tpW,
            isFullWidth: true
        )
        let agyPlans = PlanQuota.collect(local: [agyRuntime], remote: [:], now: now)
        precondition(agyPlans.map(\.id) == ["Antigravity:", "Antigravity:3p"])
        precondition(agyPlans[0].title == "Antigravity · Gemini" && agyPlans[1].badge == "Claude/GPT")
        // Protobuf step metadata: field 1 = Timestamp(seconds=1794931234), field 9 = Usage(in=13239, out=31, think=26)
        let protoBytes: [UInt8] = [
            0x0A, 0x06, 0x08, 0xA2, 0xF4, 0xF1, 0xD7, 0x06,
            0x4A, 0x07, 0x10, 0xB7, 0x67, 0x18, 0x1F, 0x48, 0x1A
        ]
        protoBytes.withUnsafeBytes { buf in
            let step = ProcessScanner.decodeAgyStepMetadata(buf)
            precondition(step?.timestamp == 1794931234 && step?.input == 13239 && step?.output == 31 && step?.thinking == 26)
        }
    }
    precondition(Fmt.modelDisplayName("claude-fable-5-1") == "Fable 5.1")
    precondition(Fmt.modelDisplayName("claude-opus-5") == "Opus 5")
    precondition(Fmt.modelDisplayName("claude-sonnet-4-5-20250929") == "Sonnet 4.5")
    precondition(Fmt.modelDisplayName("claude-3-7-sonnet-20250219") == "Sonnet 3.7")
    precondition(ProcessScanner.codexPlanLabel("prolite") == "Pro Lite")
    precondition(ProcessScanner.codexPlanLabel("plus") == "Plus")
    let now = Date().timeIntervalSince1970
    precondition(QuotaWindow(usedPct: 66, resetsAt: now - 1, capturedAt: nil).effectivePct(now: now) == 0)
    precondition(QuotaWindow(usedPct: 66, resetsAt: now + 100, capturedAt: nil).effectivePct(now: now) == 66)
    precondition(Fmt.countdown(to: now + 90, now: now) == "1m")
    precondition(Fmt.countdown(to: now + 6540, now: now) == "1h49m")
    precondition(Fmt.countdown(to: now + 2 * 86400 + 10 * 3600, now: now) == "2d10h")
    precondition(Fmt.countdown(to: now - 5, now: now) == "已重置")
    precondition(Fmt.parseISODate("2026-09-19T10:34:27.346461+00:00") != nil)   // grok 6 位小数秒
    precondition(Fmt.parseISODate("2026-09-17T09:07:45.133Z") != nil)           // claude 3 位
    precondition(Fmt.parseISODate("2026-09-17T03:14:39Z") != nil)               // 无小数

    // 探测只看可执行文件路径：别人 grep 这些名字不该算"在跑"
    precondition(ProcessScanner.isClaudeCLISession(cmd: "claude --resume abc"))
    precondition(!ProcessScanner.isClaudeCLISession(cmd: "/bin/zsh -c ps -ax | grep claude"))
    precondition(ProcessScanner.isCodexCLISession(cmd: "node /Users/x/.npm-global/bin/codex --foo"))
    precondition(!ProcessScanner.isCodexCLISession(cmd: "/Users/x/node_modules/@openai/codex-darwin-arm64/vendor/aarch64-apple-darwin/codex-path/rg"))
    precondition(!ProcessScanner.isCodexCLISession(cmd: "ssh host codex mcp-server"))

    // Codex 额度耗尽文案里的重置时刻
    precondition(Fmt.parseUsageLimitReset("You've hit your usage limit. Visit https://x to purchase more credits or try again at Sep 19th, 2026 5:03 PM.") != nil)
    precondition(Fmt.parseUsageLimitReset("try again at Oct 1st, 2026 12:00 AM") != nil)
    precondition(Fmt.parseUsageLimitReset("no reset info here") == nil)

    // 压力信号排序：按"离各自报警线的距离"，不按百分比（内存 60% 不该压住额度 55%）
    do {
        var s = ScanReport()
        s.totalMemoryGB = 64; s.freePercentage = 40          // 内存已用 60%，线 85 → margin -25
        s.diskTotalGB = 1000; s.diskFreeGB = 500; s.diskFreePct = 50   // 已用 50%，线 90 → margin -40
        s.detectedLLMs = [DetectedLLMRuntime(name: "Claude", isRunning: true, tier: "Max", detail: "",
                                             fiveHour: QuotaWindow(usedPct: 55, resetsAt: now + 3600, capturedAt: now))]
        precondition(s.tightest?.short == "内存", "60% 内存该压住 55% 额度（离线更近）")
        precondition(s.tightest?.level == 0)
        s.detectedLLMs[0].fiveHour = QuotaWindow(usedPct: 82, resetsAt: now + 3600, capturedAt: now)
        precondition(s.tightest?.short == "Claude 5h" && s.tightest?.level == 1, "额度 82% 越线 → 最紧且报警")
        s.detectedLLMs[0].fiveHour = QuotaWindow(usedPct: 99, resetsAt: now - 1, capturedAt: now)
        precondition(s.pressures.first(where: { $0.short == "Claude 5h" })?.pct == 0, "过了重置点的旧值不许再报警")
        precondition(s.pressures.contains { $0.short == "磁盘" })
    }

    // 百分位取最近秩：p95 一定落在某次真实调用上
    precondition(Fmt.percentile([100], 0.95) == 100)
    precondition(Fmt.percentile([1, 2, 3, 4, 5, 6, 7, 8, 9, 10], 0.5) == 5)
    precondition(Fmt.percentile([1, 2, 3, 4, 5, 6, 7, 8, 9, 10], 0.95) == 10)
    precondition(Fmt.percentile([], 0.5) == 0)
    precondition(Fmt.ms(0) == "—" && Fmt.ms(312) == "312ms" && Fmt.ms(4298) == "4.3s" && Fmt.ms(62_000) == "1m02s")

    // 价目表：ctx 是"全部输入"，算价前要把缓存读/写扣出来，否则新鲜 token 会被重复计价
    do {
        let t = ProcessScanner.PriceTable(json: [
            "_currency": "CNY", "_asof": "2026-09-18",
            "glm-4.7": ["in": 4.0, "cache_read": 1.0, "cache_write": 5.0, "out": 12.0],
            "zero-price-placeholder": ["in": 0, "out": 0],
        ])
        // 新鲜 60w + 缓存读 30w + 缓存写 10w + 输出 10w
        let c = t.cost(model: "glm-4.7", ctx: 1_000_000, cacheRead: 300_000, cacheWrite: 100_000, out: 100_000)!
        precondition(abs(c - (0.6 * 4.0 + 0.3 * 1.0 + 0.1 * 5.0 + 0.1 * 12.0)) < 1e-9, "算出来 \(c)")
        precondition(t.cost(model: "glm-4.7-flash", ctx: 1_000_000, cacheRead: 0, cacheWrite: 0, out: 0) != nil, "前缀命中")
        precondition(t.cost(model: "unknown-model", ctx: 999, cacheRead: 0, cacheWrite: 0, out: 9) == nil, "没价的模型不许估")
        precondition(t.cost(model: "zero-price-placeholder", ctx: 999, cacheRead: 0, cacheWrite: 0, out: 9) == nil, "占位行不算价")
        precondition(ProcessScanner.PriceTable().isEmpty)
    }

    // 用户覆盖价只按行内 Fast 倍率加价，不继承内置 priority 价或重复乘倍率。
    do {
        let row: [String: Any] = ["in": 10, "cache_read": 1, "cache_write": 12.5, "out": 50, "fast_multiplier": 2]
        let engine = CostEngine(user: ProcessScanner.PriceTable(json: ["gpt-6-astra": row]))
        func cost(_ tier: String?) -> Double {
            engine.cost(model: "gpt-6-astra", ctx: 1_000_000, cacheRead: 200_000, cacheWrite: 200_000, out: 100_000, tier: tier)!.value
        }
        precondition(abs(cost(nil) - 13.7) < 1e-9)
        for tier in ["fast", "priority", "  FAST\n", " Priority "] {
            precondition(abs(cost(tier) - 27.4) < 1e-9, "自定义 Fast 只能加价一次：\(tier)")
        }
        precondition(abs(cost("default") - 13.7) < 1e-9 && abs(cost("unknown") - 13.7) < 1e-9)
        for (ctx, read, write, out, expected): (Int64, Int64, Int64, Int64, Double) in [
            (1_000_000, 0, 0, 0, 20), (1_000_000, 1_000_000, 0, 0, 2),
            (1_000_000, 0, 1_000_000, 0, 25), (0, 0, 0, 1_000_000, 100),
        ] {
            precondition(engine.cost(model: "gpt-6-astra", ctx: ctx, cacheRead: read, cacheWrite: write, out: out, tier: "fast")!.value == expected)
        }
        var plain = row; plain.removeValue(forKey: "fast_multiplier")
        precondition(CostEngine(user: ProcessScanner.PriceTable(json: ["gpt-6-astra": plain])).cost(model: "gpt-6-astra", ctx: 1_000_000, cacheRead: 0, cacheWrite: 0, out: 0, tier: "priority")!.value == 10)
        for value: Any in [1, true, false, 0, 0.5, -1, "2", NSNull(), Double.infinity, -Double.infinity, Double.nan] {
            var invalid = row; invalid["fast_multiplier"] = value
            let table = ProcessScanner.PriceTable(json: ["gpt-6-astra": invalid])
            precondition(table.rows["gpt-6-astra"]?.fastMultiplier == 1)
            precondition(table.cost(model: "gpt-6-astra", ctx: 1_000_000, cacheRead: 0, cacheWrite: 0, out: 0, tier: "fast") == 10)
        }
        let parsed = try JSONSerialization.jsonObject(with: Data(#"{"gpt-6-astra":{"in":10,"fast_multiplier":true}}"#.utf8)) as! [String: Any]
        precondition(ProcessScanner.PriceTable(json: parsed).rows["gpt-6-astra"]?.fastMultiplier == 1, "JSON boolean 不能当倍率")
    } catch { preconditionFailure("自定义 Fast 价自测失败：\(error)") }

    // 峰谷价：同一模型同一用量，峰时按峰价、闲时按闲价；没配 _peak/offpeak 就恒用峰价（老行为）
    do {
        let json: [String: Any] = [
            "_currency": "CNY",
            "_peak": ["tz": "Asia/Shanghai", "windows": ["09:00-12:00", "14:00-18:00"]],
            "ds": ["in": 9.0, "cache_read": 0.3, "out": 27.0, "fast_multiplier": 2, "offpeak": ["in": 4.5, "cache_read": 0.15, "out": 13.5]],
            "flat": ["in": 2.0, "out": 4.0],
        ]
        let t = ProcessScanner.PriceTable(json: json)
        func at(_ hhmm: String) -> Date {
            var comp = DateComponents()
            comp.year = 2026; comp.month = 9; comp.day = 22
            comp.hour = Int(hhmm.prefix(2)); comp.minute = Int(hhmm.suffix(2))
            var cal = Calendar(identifier: .gregorian)
            cal.timeZone = TimeZone(identifier: "Asia/Shanghai")!
            return cal.date(from: comp)!
        }
        // 100 万新鲜输入 + 100 万输出
        precondition(abs((t.cost(model: "ds", ctx: 1_000_000, cacheRead: 0, cacheWrite: 0, out: 1_000_000, at: at("10:00")) ?? -1) - 36.0) < 1e-9, "峰时该是 9+27")
        precondition(abs((t.cost(model: "ds", ctx: 1_000_000, cacheRead: 0, cacheWrite: 0, out: 1_000_000, at: at("20:00")) ?? -1) - 18.0) < 1e-9, "闲时该是 4.5+13.5")
        precondition(abs((t.cost(model: "ds", ctx: 1_000_000, cacheRead: 0, cacheWrite: 0, out: 1_000_000, at: at("12:30")) ?? -1) - 18.0) < 1e-9, "12:30 落在窗口外")
        precondition(t.cost(model: "flat", ctx: 1_000_000, cacheRead: 0, cacheWrite: 0, out: 1_000_000, at: at("20:00")) == 6.0, "没配闲时价就全天同价")
        precondition(t.cost(model: "ds", ctx: 1_000_000, cacheRead: 0, cacheWrite: 0, out: 1_000_000) == 36.0, "不传时间恒用峰价")
        precondition(t.cost(model: "ds", ctx: 1_000_000, cacheRead: 0, cacheWrite: 0, out: 1_000_000, at: at("10:00"), tier: "fast") == 72.0)
        precondition(t.cost(model: "ds", ctx: 1_000_000, cacheRead: 0, cacheWrite: 0, out: 1_000_000, at: at("20:00"), tier: "priority") == 36.0)
    }

    // 价格同步：0 价不算价；同名模型在多 provider 下出现时，优先 provider 的那条赢
    do {
        let root: [String: Any] = [
            "deepseek": ["models": ["deepseek-v4-pro": ["cost": ["input": 0.435, "output": 0.87, "cache_read": 0.003625]]]],
            "some-aggregator": ["models": ["deepseek-v4-pro": ["cost": ["input": 9.0, "output": 27.0]]]],
            "empty-provider": ["models": ["nothing": ["cost": ["input": 0, "output": 0]]]],
        ]
        let parsed = PriceSync.parse(root)
        precondition(parsed["deepseek-v4-pro"]?["in"] == 0.435, "优先 provider 该赢，实际 \(String(describing: parsed["deepseek-v4-pro"]))")
        precondition(parsed["nothing"] == nil, "0 价不算价")
        precondition(parsed.count == 1, "实际 \(parsed.count) 条")
    }

    // 订阅制 Coding Plan 的额度估算：滚动窗口内的请求数 ÷ 上限
    do {
        let stamps: [TimeInterval] = (0..<600).map { now - Double($0) * 10 }      // 最近 100 分钟里 600 次
        let w = ProcessScanner.rollingWindow(stamps, seconds: 5 * 3600, limit: 1200, now: now)!
        precondition(w.usedPct == 50, "600/1200 该是 50%，实际 \(w.usedPct)")
        precondition(abs((w.resetsAt ?? 0) - (stamps.min()! + 5 * 3600)) < 1, "重置点 = 窗口内最早一次 + 窗口长")
        let old = ProcessScanner.rollingWindow([now - 6 * 3600], seconds: 5 * 3600, limit: 1200, now: now)!
        precondition(old.usedPct == 0, "窗口外的调用不该算")
        precondition(ProcessScanner.rollingWindow(stamps, seconds: 3600, limit: 0, now: now) == nil, "没填上限就不估")
    }

    // 内存吃紧才立刻收割，且 5 分钟内不重复
    precondition(AppDelegate.shouldReapForMemory(usedPct: 90, lastCleanAt: 0, now: now))
    precondition(!AppDelegate.shouldReapForMemory(usedPct: 60, lastCleanAt: 0, now: now), "内存不紧就别动")
    precondition(!AppDelegate.shouldReapForMemory(usedPct: 90, lastCleanAt: now - 60, now: now), "1 分钟前刚清过")
    precondition(AppDelegate.shouldReapForMemory(usedPct: 90, lastCleanAt: now - 400, now: now))

    // 限流响应头 → 额度（各家写法不同，统一按"去掉 limit/remaining/reset 后同族"配对）
    do {
        // Anthropic：族名在前，reset 是 ISO8601
        let a = ProcessScanner.parseRateLimitHeaders([
            "anthropic-ratelimit-requests-limit": "1000",
            "anthropic-ratelimit-requests-remaining": "900",
            "anthropic-ratelimit-requests-reset": "2026-09-18T12:00:00Z",
            "anthropic-ratelimit-tokens-limit": "100000",
            "anthropic-ratelimit-tokens-remaining": "20000",      // 更紧 → 应该选这族
            "anthropic-ratelimit-tokens-reset": "2026-09-18T12:00:00Z",
        ], now: now)!
        precondition(a.usedPct == 80 && a.label == "tokens", "实际 \(a)")
        precondition(a.resetsAt != nil)

        // OpenAI：kind 在中间，reset 是时长
        let o = ProcessScanner.parseRateLimitHeaders([
            "x-ratelimit-limit-requests": "500",
            "x-ratelimit-remaining-requests": "125",
            "x-ratelimit-reset-requests": "6m0s",
        ], now: now)!
        precondition(o.usedPct == 75 && o.label == "requests", "实际 \(o)")
        precondition(abs((o.resetsAt ?? 0) - (now + 360)) < 1, "6m0s = 360 秒")

        // GitHub/通用：epoch 秒（真实抓的样本形态）
        let g = ProcessScanner.parseRateLimitHeaders([
            "x-ratelimit-limit": "60", "x-ratelimit-remaining": "58",
            "x-ratelimit-used": "2", "x-ratelimit-resource": "core",
            "x-ratelimit-reset": "1789727826",
        ], now: now)!
        precondition(g.usedPct == 3, "58/60 → 已用 3%，实际 \(g.usedPct)")
        precondition(abs((g.resetsAt ?? 0) - 1789727826) < 1)

        // 毫秒时间戳 / 纯相对秒数
        precondition(abs((ProcessScanner.parseResetValue("1789727826000", now: now) ?? 0) - 1789727826) < 1)
        precondition(abs((ProcessScanner.parseResetValue("30", now: now) ?? 0) - (now + 30)) < 1)
        precondition(abs((ProcessScanner.parseResetValue("1h2m3s", now: now) ?? 0) - (now + 3723)) < 1)
        // 没有 limit/remaining 配对就不瞎猜
        precondition(ProcessScanner.parseRateLimitHeaders(["x-ratelimit-reset": "60"], now: now) == nil)
        precondition(ProcessScanner.parseRateLimitHeaders(["content-type": "application/json"], now: now) == nil)
    }

    // 记账覆盖体检：只抠变量名与主机，同一行的 key 一律不碰
    do {
        let pfx = "http://127.0.0.1:18790/"
        let a = ProcessScanner.parseBaseURLLine("  export ANTHROPIC_BASE_URL=http://127.0.0.1:18790/https://open.bigmodel.cn/api/anthropic", proxyPrefix: pfx)!
        precondition(a.name == "ANTHROPIC_BASE_URL" && a.host == "open.bigmodel.cn" && a.proxied)
        let b = ProcessScanner.parseBaseURLLine("OPENAI_API_BASE='https://api.deepseek.com/v1'", proxyPrefix: pfx)!
        precondition(b.host == "api.deepseek.com" && !b.proxied)
        precondition(ProcessScanner.parseBaseURLLine("# ANTHROPIC_BASE_URL=https://x.com", proxyPrefix: pfx) == nil, "注释行不算")
        precondition(ProcessScanner.parseBaseURLLine("export ANTHROPIC_API_KEY=sk-ant-xxxx", proxyPrefix: pfx) == nil, "key 行不该被当成 BASE_URL")
        precondition(ProcessScanner.parseBaseURLLine("alias cc='claude'", proxyPrefix: pfx) == nil)
        // zsh 里这些行普遍以续行符结尾，别被它吃掉
        let c = ProcessScanner.parseBaseURLLine("    ANTHROPIC_BASE_URL=http://127.0.0.1:18790/https://openrouter.ai/api \\", proxyPrefix: pfx)!
        precondition(c.host == "openrouter.ai" && c.proxied, "实际 \(c)")
        let d = ProcessScanner.parseBaseURLLine("  ANTHROPIC_BASE_URL=\"http://127.0.0.1:18790/http://localhost:18080\" \\", proxyPrefix: pfx)!
        precondition(d.host == "localhost:18080" && d.proxied, "实际 \(d)")
    }

    // 燃烧速率：窗口长度 + 重置点 → 不用攒历史采样
    do {
        // 5h 窗口过了 1 小时用掉 20% → 4%/h，到重置(还剩 4h)会到 100%
        let w = QuotaWindow(usedPct: 20, resetsAt: now + 4 * 3600, capturedAt: now, windowSeconds: 5 * 3600)
        let b = w.burn(now: now)!
        precondition(abs(b.pctPerHour - 20.0) < 0.01, "1 小时用 20% = 20%/h，实际 \(b.pctPerHour)")
        precondition(b.projectedAtReset == 100, "实际 \(b.projectedAtReset)")
        precondition(b.exhaustAt != nil && abs(b.exhaustAt! - (now + 4 * 3600)) < 60)
        // 慢速：4h 才用 10% → 到重置只有 12%，不该报"会打满"
        let slow = QuotaWindow(usedPct: 10, resetsAt: now + 3600, capturedAt: now, windowSeconds: 5 * 3600)
        precondition(slow.burn(now: now)!.exhaustAt == nil)
        // 窗口刚开头 / 没窗口长度 / 已过重置 → 一律不推算，不瞎猜
        precondition(QuotaWindow(usedPct: 5, resetsAt: now + 17_500, capturedAt: now, windowSeconds: 5 * 3600).burn(now: now) == nil)  // 窗口才过 500 秒
        precondition(QuotaWindow(usedPct: 50, resetsAt: now + 3600, capturedAt: now).burn(now: now) == nil)
        precondition(QuotaWindow(usedPct: 50, resetsAt: now - 1, capturedAt: now, windowSeconds: 5 * 3600).burn(now: now) == nil)
        precondition(QuotaWindow(usedPct: 100, resetsAt: now + 3600, capturedAt: now, windowSeconds: 5 * 3600).burn(now: now) == nil, "已打满不推算")

        // 近期速度优先：窗口均速只有 4%/h，但近 30 分钟在以 60%/h 猛烧 → 必须按近期算
        var hot = QuotaWindow(usedPct: 20, resetsAt: now + 4 * 3600, capturedAt: now, windowSeconds: 5 * 3600)
        hot.recentPctPerHour = 60; hot.recentSpanMinutes = 30
        let hb = hot.burn(now: now)!
        precondition(hb.isRecent && hb.basis == "近 30 分钟")
        precondition(hb.projectedAtReset == 260, "20 + 60*4 = 260，实际 \(hb.projectedAtReset)")
        precondition(hb.exhaustAt != nil && abs(hb.exhaustAt! - (now + 80.0 / 60 * 3600)) < 60)
        // 跨度不足 10 分钟 → 噪声太大，退回窗口均速
        var noisy = QuotaWindow(usedPct: 20, resetsAt: now + 4 * 3600, capturedAt: now, windowSeconds: 5 * 3600)
        noisy.recentPctPerHour = 60; noisy.recentSpanMinutes = 3
        precondition(noisy.burn(now: now)!.basis == "本窗口均")
        // 有近期速度时，窗口刚开头也能算（不必等满 15 分钟）
        var early = QuotaWindow(usedPct: 2, resetsAt: now + 17_700, capturedAt: now, windowSeconds: 5 * 3600)
        early.recentPctPerHour = 12; early.recentSpanMinutes = 15
        precondition(early.burn(now: now)?.isRecent == true)
    }

    // 会话日志保留期硬下限 7 天（本工具自己要读近两天的文件算额度）
    precondition(ProcessScanner.effectiveRetention(30) == 30)
    precondition(ProcessScanner.effectiveRetention(3) == 7)
    precondition(ProcessScanner.effectiveRetention(0) == 7)
    precondition(ProcessScanner.effectiveRetention(-99) == 7)

    // ssh 主机名会被拼进 shell 命令 → 只放行合法主机名
    precondition(ProcessScanner.isValidSSHHost("fixture-host"))
    precondition(ProcessScanner.isValidSSHHost("fixture@192.0.2.9"))
    precondition(!ProcessScanner.isValidSSHHost("-Fx"))
    precondition(!ProcessScanner.isValidSSHHost("-oProxyCommand=x"))
    precondition(!ProcessScanner.isValidSSHHost("-fixture@host"))
    precondition(!ProcessScanner.isValidSSHHost("fixture@-host"))
    precondition(!ProcessScanner.isValidSSHHost("fixture-host; rm -rf ~"))
    precondition(!ProcessScanner.isValidSSHHost("$(whoami)"))
    precondition(!ProcessScanner.isValidSSHHost("a`id`b"))
    precondition(!ProcessScanner.isValidSSHHost(""))

    // 网络解析只用文档地址；不把本机出口、节点或账户信息写进测试。
    do {
        let trace = parseTrace("fl=fixture\nip=192.0.2.7\nloc=US\ncolo=SJC\n")!
        precondition(trace.ip == "192.0.2.7" && trace.loc == "US" && trace.colo == "SJC")
        precondition(parseTrace(" colo=NRT\r\nloc=JP\r\nip=198.51.100.8\r\n")?.colo == "NRT")
        precondition(parseTrace("ip=not-an-ip\nloc=US\ncolo=SJC") == nil)
        precondition(parseTrace("ip=192.0.2.7\nloc=US") == nil)
        precondition(parseTrace("<html>unavailable</html>") == nil)
        precondition(rate(prev: UInt64(100), cur: 300, dt: 2) == 100)
        precondition(rate(prev: UInt64(100), cur: 100, dt: 2) == 0)
        precondition(rate(prev: UInt64.max, cur: 2, dt: 2) == nil)
        precondition(rate(prev: UInt64(100), cur: 1, dt: 2) == nil)
        precondition(rate(prev: UInt64(0), cur: 1, dt: 0) == nil)
        precondition(rate(prev: UInt64(0), cur: 1, dt: .infinity) == nil)
        precondition(rate(prev: Int64(-1), cur: 1, dt: 2) == nil)
        precondition(ipv6Verdict(traceIP: "149.119.151.8", httpStatus: 200).blocked)  // IPv4 映射：走隧道，不是泄漏
        precondition(!ipv6Verdict(traceIP: "240e:390::1", httpStatus: 200).blocked)
        precondition(ipv6Verdict(traceIP: nil, httpStatus: 0).blocked)
        precondition(!ipv6Verdict(traceIP: nil, httpStatus: 200).blocked)
        precondition(dnsVerdict([]) == .unknown)
        precondition(dnsVerdict(["192.0.2.1"]) == .unknown)
        precondition(dnsVerdict(["198.18.0.1", "127.0.0.1"]) == .proxyOK)
        precondition(dnsVerdict(["198.19.255.254"]) == .proxyOK)
        precondition(dnsVerdict(["198.20.0.1"]) == .unknown)
        precondition(dnsVerdict(["198.18.0.999"]) == .unknown)
        precondition(dnsVerdict(["127.0.0.1", "192.0.2.1"]) == .unknown)
        // 这是 DNS 规则中必须识别的公共服务地址，不是本机或节点地址。
        precondition(dnsVerdict(["127.0.0.1", "223.5.5.5"]) == .domesticWarning)
        let dns = "nameserver[0] : 203.0.113.1\nresolver #11\n nameserver[0] : 203.0.113.2\nresolver #1\n nameserver[0] : 192.0.2.1\n nameserver[1] : 198.51.100.1\nresolver #2\n nameserver[0] : 203.0.113.3"
        precondition(NetworkScanner.parseDNS(dns) == ["192.0.2.1", "198.51.100.1"])
        precondition(NetworkScanner.parseDNS("resolver #1\n nameserver[0] : 192.0.2.1\nresolver #1\n nameserver[0] : 203.0.113.1") == ["192.0.2.1"])
        let counters = NetworkScanner.parseNetstat("Name Mtu Network Address Ipkts Ierrs Ibytes Opkts Oerrs Obytes Coll\nen0 1500 <Link#1> fixture 1 0 1024 2 0 2048 0", iface: "en0")!
        precondition(counters.input == 1024 && counters.output == 2048)
        precondition(NetworkScanner.parseNetstat("no counters", iface: "en0") == nil)
        precondition(NetworkScanner.isGlobalIPv6("2001:db8::1"))
        precondition(!NetworkScanner.isGlobalIPv6("fe80::1") && !NetworkScanner.isGlobalIPv6("fd00::1"))
        precondition(NetworkScanner.validatedClashURL("http://127.0.0.1:9090") != nil)
        precondition(NetworkScanner.validatedClashURL("http://localhost:9090")?.host == "127.0.0.1")
        precondition(NetworkScanner.validatedClashURL("http://192.0.2.1:9090") == nil)
        precondition(NetworkScanner.validatedClashURL("http://127.0.0.1:9090/?url=fixture") == nil)
        let connections = NetworkScanner.parseConnections(["connections": [
            ["metadata": ["host": "API.OPENAI.COM."], "chains": ["fixture-exit", "fixture-select"], "rule": "DomainSuffix", "rulePayload": "openai.com"],
            ["metadata": ["host": "api.openai.com"], "chains": ["fixture-exit", "fixture-select"]],
            ["metadata": ["host": "chatgpt.com"], "chains": ["fixture-direct"]],
            ["metadata": ["host": "generativelanguage.googleapis.com"], "chains": ["fixture-gemini"]],
            ["metadata": ["host": "notopenai.com"], "chains": ["fixture-unmatched"]]
        ]])!
        let api = connections.first { $0.name == "OpenAI API" }!
        precondition(api.count == 2 && api.chains == ["fixture-exit → fixture-select"] && api.rules == ["DomainSuffix:openai.com"])
        precondition(connections.first { $0.name == "ChatGPT/Codex" }?.count == 1)
        precondition(connections.first { $0.name == "Gemini" }?.count == 1)
        precondition(NetworkScanner.parseConnections([:]) == nil)
        var first = AIExitStatus(id: "fixture", name: "Fixture AI", host: "example.test")
        var second = first
        second.ip = "192.0.2.1"; second.loc = "US"; second.capturedAt = 1
        precondition(exitChange(previous: first, current: second) == nil)
        first = second
        precondition(exitChange(previous: first, current: second) == nil)
        second.ip = "198.51.100.1"
        precondition(exitChange(previous: first, current: second)?.isCountryChange == false)
        second = first; second.loc = "JP"
        precondition(exitChange(previous: first, current: second)?.isCountryChange == true)
        precondition(AppDelegate.shouldNotifyExit(lastAt: nil, now: 1))
        precondition(!AppDelegate.shouldNotifyExit(lastAt: 1, now: 600))
        precondition(AppDelegate.shouldNotifyExit(lastAt: 1, now: 601))
    }

    do {
        let suite = "vibedeck-selftest-" + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(2, forKey: "vg.tab")
        DashboardView.migrateTabSelection(defaults: defaults)
        precondition(defaults.integer(forKey: "vg.tab") == 4)
        defaults.set(2, forKey: "vg.tab")
        DashboardView.migrateTabSelection(defaults: defaults)
        precondition(defaults.integer(forKey: "vg.tab") == 2, "迁移只能执行一次")
        // 隐藏 API 页后，旧选择不能停在已经不存在的分段上；重新打开时保留。
        defaults.set(false, forKey: "vg.showAPITab")
        defaults.set(1, forKey: "vg.tab")
        DashboardView.migrateTabSelection(defaults: defaults)
        precondition(defaults.integer(forKey: "vg.tab") == 0, "隐藏 API 页要退出 1")
        defaults.set(true, forKey: "vg.showAPITab")
        defaults.set(1, forKey: "vg.tab")
        DashboardView.migrateTabSelection(defaults: defaults)
        precondition(defaults.integer(forKey: "vg.tab") == 1, "显示 API 页时保留 1")
    }

    // 设备作用域：序列化往返 + 「来源属于哪台设备」的归属判定
    do {
        precondition(DeviceScope.from(key: "all") == .all)
        precondition(DeviceScope.from(key: "local") == .local)
        precondition(DeviceScope.from(key: "remote:wsl") == .remote("wsl"))
        precondition(DeviceScope.from(key: "remote:") == .all, "空主机名回落全部")
        precondition(DeviceScope.from(key: "nonsense") == .all)
        precondition(DeviceScope.all.key == "all")
        precondition(DeviceScope.local.key == "local")
        precondition(DeviceScope.remote("wsl").key == "remote:wsl")
        precondition(DeviceScope.from(key: DeviceScope.remote("box").key) == .remote("box"))
        precondition(DeviceScope.remote("gone").resolved(hosts: ["wsl", "gpu"]) == .all, "主机被删后回落全部")
        precondition(DeviceScope.remote("wsl").resolved(hosts: ["wsl", "gpu"]) == .remote("wsl"))

        let hosts = ["wsl", "gpu"]
        precondition(DeviceScope.includes(source: "Claude", scope: .all, hosts: hosts))
        precondition(DeviceScope.includes(source: "OpenCode · wsl", scope: .all, hosts: hosts))
        precondition(DeviceScope.includes(source: "Claude", scope: .local, hosts: hosts))
        precondition(DeviceScope.includes(source: "OpenCode", scope: .local, hosts: hosts))
        precondition(DeviceScope.includes(source: "API · GLM", scope: .local, hosts: hosts), "API 记账算本机")
        precondition(!DeviceScope.includes(source: "OpenCode · wsl", scope: .local, hosts: hosts), "远程来源不算本机")
        precondition(!DeviceScope.includes(source: "OpenCode · removed", scope: .local, hosts: hosts), "已移除远程设备的历史不混入本机")
        precondition(DeviceScope.includes(source: "OpenCode · wsl", scope: .remote("wsl"), hosts: hosts))
        precondition(!DeviceScope.includes(source: "OpenCode · gpu", scope: .remote("wsl"), hosts: hosts), "别的远程主机不算")
        precondition(!DeviceScope.includes(source: "Claude", scope: .remote("wsl"), hosts: hosts), "本机来源不算远程")

        var localCodex = CLIUsage(name: "Codex")
        localCodex.ctx = 100; localCodex.cacheRead = 60; localCodex.out = 10; localCodex.requests = 2
        let localRows = [localCodex, CLIUsage(name: "Claude Code")]
        let today: [String: UsageHistory.Totals] = [
            "Codex": .init(ctx: 150, cacheRead: 60, out: 15, turns: 3),
            "Codex · wsl": .init(ctx: 300, cacheRead: 200, out: 30, think: 5, turns: 3),
            "Codex · gpu": .init(ctx: 500, cacheRead: 400, out: 50, think: 7, turns: 4),
            "OpenCode": .init(ctx: 20, out: 2, turns: 1),
            "API · Codex": .init(ctx: 9000, out: 900, turns: 90)
        ]
        let allRows = DeviceScope.todayUsage(local: localRows, history: today, scope: .all)
        let allCodex = allRows.first { $0.name == "Codex" }!
        precondition(allCodex.ctx == 950 && allCodex.out == 95 && allCodex.cacheRead == 660 && allCodex.think == 12)
        precondition(allCodex.requests == 10, "全部合并各设备，本机实时行和 API 代理不重复计数")
        precondition(allRows.first { $0.name == "opencode" }?.ctx == 20)
        let localOnly = DeviceScope.todayUsage(local: localRows, history: today, scope: .local)
        precondition(localOnly.first { $0.name == "Codex" }?.ctx == 150, "以包括归档记录的历史为准")
        let wslOnly = DeviceScope.todayUsage(local: localRows, history: today, scope: .remote("wsl"))
        precondition(wslOnly.count == 1 && wslOnly[0].ctx == 300 && wslOnly[0].requests == 3)
        precondition(DeviceScope.todayUsage(local: localRows, history: [:], scope: .remote("wsl")).isEmpty)
        precondition(DeviceScope.todayUsage(local: localRows, history: [:], scope: .local).first { $0.name == "Codex" }?.ctx == 0)
        precondition(DeviceScope.todayUsage(local: localRows, history: [:], scope: .all, historyReady: false).first { $0.name == "Codex" }?.ctx == 100)
        precondition(DeviceScope.todayUsage(local: localRows, history: today, scope: .remote("wsl"), historyReady: false).isEmpty)
        var grok = CLIUsage(name: "Grok"); grok.turns = 7; grok.note = "no token fields"
        // Grok now has per-turn usage history; the live turn-only row is replaced by it once history is ready.
        precondition(DeviceScope.todayUsage(local: [grok], history: today, scope: .all, historyReady: false).first { $0.name == "Grok" }?.turns == 7)
        var grokToday = today; grokToday["Grok · wsl"] = .init(ctx: 40, out: 4, turns: 2)
        let grokRow = DeviceScope.todayUsage(local: [grok], history: grokToday, scope: .all).first { $0.name == "Grok" }
        precondition(grokRow?.ctx == 40 && grokRow?.requests == 2, "Grok rows come from collected history")
        do {
            // GLM quota: unit 3 = hours (5h window), unit 6 = weeks.
            let wire: [String: Any] = ["code": 200, "data": ["level": "pro", "limits": [
                ["unit": 6, "number": 1, "percentage": 24, "nextResetTime": 1793181302976],
                ["unit": 3, "number": 5, "percentage": 2, "nextResetTime": 1793037465914]]]]
            let glm = ProcessScanner.parseGLMQuota(wire, key: "abcd1234", now: 1793022443)!
            precondition(glm.tier == "Coding Pro" && glm.fiveHour?.usedPct == 2 && glm.fiveHour?.windowSeconds == 18000)
            precondition(glm.weekly?.usedPct == 24 && glm.weekly?.windowSeconds == 604800 && glm.weekly?.resetsAt == 1793181302.976)
            precondition(ProcessScanner.parseGLMQuota(["code": 401, "msg": "expired"], key: "k", now: 0) == nil)
            // Grok usage.json → per-turn records with xAI's own cost.
            let dir = NSTemporaryDirectory() + "vibedeck-grok-\(UUID().uuidString)"
            try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
            let usage = #"{"sessionId":"s1","turns":[{"turnNumber":1,"endedAt":"2026-10-26T10:34:27.549822720+00:00","inputTokens":17394,"outputTokens":39,"cachedReadTokens":1664,"cacheCreationTokens":0,"reasoningTokens":31,"costUsdTicks":110588400,"primaryModelId":"grok-4.7-build"}]}"#
            FileManager.default.createFile(atPath: dir + "/usage.json", contents: Data(usage.utf8))
            let turn = GrokUsage.records(path: dir + "/usage.json")["grok:s1:1"]!
            precondition(turn.usage.ctx == 17394 && turn.usage.cacheRead == 1664 && turn.usage.out == 39 && turn.usage.think == 31)
            precondition(abs(turn.billed!.value - 0.01105884) < 1e-9 && turn.billed!.currency == "USD" && turn.model == "grok-4.7-build")
            precondition(abs(turn.timestamp - 1793010867.549) < 0.01)
            // DSH ledger split by provider:model keeps DSH's own CNY cost; free relay models cost 0.
            let ledger = #"{"days":{"2026-10-25":{"input":10,"output":2,"cacheRead":5,"byProviderModel":{"deepseek-official:deepseek-flash":{"input":8,"output":2,"cacheRead":5,"costCny":0.5},"magpie:opencode-zen-free/glm-5.3-flash-free":{"input":2,"output":0,"cacheRead":0,"costCny":0}}}}}"#
            FileManager.default.createFile(atPath: dir + "/ledger.json", contents: Data(ledger.utf8))
            let dsh = DSHUsage.read(path: dir + "/ledger.json", now: 1793022443)!.records
            precondition(dsh.count == 2 && dsh["dsh:2026-10-25:deepseek-official:deepseek-flash"]?.billed == .init(value: 0.5, currency: "CNY"))
            precondition(dsh["dsh:2026-10-25:magpie:opencode-zen-free/glm-5.3-flash-free"]?.model == "opencode-zen-free/glm-5.3-flash-free")
            try? FileManager.default.removeItem(atPath: dir)
            // Remote DSH / Grok records and their reported cost.
            let remote = RemoteCollector.parseCLIRecords(jsonl: """
            {"k":"dsh","id":"m1","t":1793018920.3,"m":"deepseek-flash","p":"magpie","in":5560,"cr":384,"cw":0,"out":95,"th":0,"s":"session-a"}
            {"k":"dsh","id":"m2","t":1793018921.3,"m":"opencode-zen-free/x-free","in":10,"cr":0,"out":1,"c":0,"cur":"USD"}
            {"k":"grok","id":"s1:1","t":1793010867.5,"m":"grok-4.7-build","in":17394,"cr":1664,"out":39,"th":31,"c":0.011,"cur":"USD"}
            {"__ok__":true,"count":3,"max_mtime":1}
            """, host: "wsl")
            precondition(remote.ok && remote.records.count == 3)
            precondition(remote.records.contains { $0.source == "DSH · wsl" && $0.id == "dsh:m1" && $0.billed == nil && $0.usage.ctx == 5560 })
            precondition(remote.records.contains { $0.id == "dsh:m2" && $0.billed?.value == 0 })
            precondition(remote.records.contains { $0.source == "Grok · wsl" && $0.billed?.value == 0.011 })
        }
        var snapshot = UsageHistory.Snapshot()
        let midnight = Fmt.parseISODate("2026-10-01T16:00:00Z")!
        let timeZone = TimeZone(identifier: "Asia/Shanghai")!
        snapshot.capturedAt = midnight - 1; snapshot.todayBySource = today
        precondition(snapshot.currentDaySources(at: midnight - 1, timeZone: timeZone) == today)
        let nextDay = snapshot.currentDaySources(at: midnight, timeZone: timeZone)
        precondition(nextDay.isEmpty)
        precondition(DeviceScope.todayUsage(local: localRows, history: nextDay, scope: .all,
                                          historyReady: snapshot.capturedAt > 0).first { $0.name == "Codex" }?.ctx == 0,
                     "昨日快照进入新一天后不能回退旧的本机今日行")
    }

    do {
        precondition(UsageHistory.levels([]) == [])
        precondition(UsageHistory.levels([0, 0, -1]) == [0, 0, 0])
        precondition(UsageHistory.levels([0, 1, 2, 3, 4, 5]) == [0, 1, 2, 3, 4, 5])
        precondition(Set(UsageHistory.levels([10, 10, 10])).count == 1)
        let boundary = Fmt.parseISODate("2026-09-18T16:00:00Z")!
        let zone = TimeZone(identifier: "Asia/Shanghai")!
        precondition(UsageHistory.dayKey(timestamp: boundary, timeZone: zone) == "2026-09-19")
        precondition(UsageHistory.dayKey(timestamp: boundary - 1, timeZone: zone) == "2026-09-18")
        precondition(UsageHistory.dayKey(timestamp: boundary, timeZone: TimeZone(secondsFromGMT: 0)!) == "2026-09-18")
        let last = UsageHistory.codexLastTokenUsage(["input_tokens": 100, "cached_input_tokens": 40, "output_tokens": 10, "reasoning_output_tokens": 2])
        precondition(last.ctx == 100 && last.cacheRead == 40 && last.out == 10 && last.think == 2)
        let delta = UsageHistory.codexCumulativeDelta(previous: ["input_tokens": 100, "output_tokens": 10], current: ["input_tokens": 130, "output_tokens": 15])!
        precondition(delta.ctx == 30 && delta.out == 5)
        precondition(UsageHistory.codexCumulativeDelta(previous: ["input_tokens": 100], current: ["input_tokens": 10]) == nil)
        var prior: [String: Int64]?
        let one: [String: Int64] = ["input_tokens": 100, "cached_input_tokens": 40, "output_tokens": 10]
        let two: [String: Int64] = ["input_tokens": 200, "cached_input_tokens": 80, "output_tokens": 20]
        precondition(UsageHistory.codexUsage(info: ["last_token_usage": one, "total_token_usage": one], previous: &prior)?.usage.ctx == 100)
        precondition(UsageHistory.codexUsage(info: ["last_token_usage": one, "total_token_usage": two], previous: &prior)?.usage.ctx == 100)
        precondition(UsageHistory.codexUsage(info: ["last_token_usage": one, "total_token_usage": two], previous: &prior) == nil)
        precondition(UsageHistory.codexUsage(info: [:], previous: &prior) == nil)
        let a = UsageHistory.Record(id: "fixture-request", source: "Claude", timestamp: boundary, model: "fixture-model", usage: last)
        var updated = a; updated.usage.out = 20
        let merged = UsageHistory.deduplicateClaude(["file-a": [a, updated], "file-b": [updated]])
        precondition(merged.count == 1 && merged[a.id]?.usage.out == 20)
        precondition(Fmt.tokens(10_000) == "1.0 万" && Fmt.tokens(100_000_000) == "1.00 亿")
    }

    // opencode：total = input + output + reasoning + cache.read + cache.write，映射后必须等于 ctx + out
    do {
        let row = OpenCodeUsage.Row(id: "msg_fixture", session: "ses_fixture", provider: "deepseek", model: "deepseek-v4-pro",
                                    createdAt: 1_781_494_632, input: 22_011, output: 328, reasoning: 72, cacheRead: 3_968, cacheWrite: 0, seconds: 4)
        let totals = OpenCodeUsage.totals(row)
        precondition(totals.ctx == 25_979 && totals.cacheRead == 3_968 && totals.cacheWrite == 0, "实际 \(totals)")
        precondition(totals.out == 400 && totals.think == 72, "思考要含在输出里")
        precondition(totals.tokenTotal == 26_379, "必须等于 opencode 的 total")
        let records = OpenCodeUsage.records(rows: [row])
        precondition(records["msg_fixture"]?.source == "OpenCode" && records["msg_fixture"]?.session == "ses_fixture")
        precondition(records["msg_fixture"]?.model == "deepseek-v4-pro")
        precondition(records["msg_fixture"]?.timing?.speed(output: 400, proxy: false) == 100)
        for seconds in [0.5, 601, -1] {
            var invalid = row; invalid.seconds = seconds
            precondition(OpenCodeUsage.records(rows: [invalid])[invalid.id]?.timing?.speed(output: 400, proxy: false) == nil)
        }
        let blank = OpenCodeUsage.Row(id: "", session: nil, provider: "", model: "", createdAt: 0,
                                      input: 1, output: 0, reasoning: 0, cacheRead: 0, cacheWrite: 0)
        precondition(OpenCodeUsage.records(rows: [blank]).isEmpty, "没有 id 的行不许进统计")
    }

    // 远程采集：坏行跳过、哨兵说成功才认、max_u 供增量游标
    do {
        let jsonl = """
        {"id":"msg_a","t":1781494632,"u":1781494641564,"s":"ses_1","m":"deepseek-v4-flash","p":"deepseek","in":229,"out":387,"r":28,"cr":7680,"cw":0,"seconds":5}
        这一行不是 JSON
        {"id":"msg_b","t":1781494641,"u":1781494646770,"s":"ses_1","m":"deepseek-v4-flash","p":"deepseek","in":0,"out":0,"r":0,"cr":0,"cw":0}
        {"__ok__":true,"count":2,"max_u":1781494646770}
        """
        let parsed = RemoteCollector.parse(jsonl: jsonl, source: "OpenCode · fixture-host")
        precondition(parsed.ok && parsed.records.count == 2, "实际 \(parsed.records.count) 条")
        precondition(parsed.maxUpdated == 1_781_494_646_770, "实际 \(parsed.maxUpdated)")
        precondition(parsed.records.allSatisfy { $0.source == "OpenCode · fixture-host" })
        precondition(parsed.records.first { $0.id == "msg_a" }?.usage.tokenTotal == 8_324)
        precondition(parsed.records.first { $0.id == "msg_a" }?.timing?.speed(output: 415, proxy: false) == 83)
        precondition(parsed.records.first { $0.id == "msg_b" }?.timing == nil, "old collector remains compatible")
        precondition(!RemoteCollector.parse(jsonl: #"{"__ok__":false,"error":"x"}"#, source: "s").ok, "哨兵说失败就不认")
        precondition(!RemoteCollector.parse(jsonl: #"{"id":"a","t":1}"#, source: "s").ok, "没有哨兵不能当成功")
    }

    // opencode 真库路径：临时建库 → 走完整汇总 → 库被删/读坏都要保留已缓存历史
    do {
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("vibedeck-opencode-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let dbPath = root.appendingPathComponent("opencode.db").path
        var handle: OpaquePointer?
        precondition(sqlite3_open(dbPath, &handle) == SQLITE_OK && handle != nil, "临时库建不出来")
        defer { sqlite3_close(handle) }
        let seed = """
        CREATE TABLE message(id text primary key, session_id text not null, time_created integer not null, time_updated integer not null, data text not null);
        INSERT INTO message VALUES ('msg_1','ses_1',1781494632598,1781494632598,'{"role":"assistant","providerID":"deepseek","modelID":"deepseek-v4-pro","time":{"created":1781494632598,"completed":1781494636598},"tokens":{"total":26379,"input":22011,"output":328,"reasoning":72,"cache":{"read":3968,"write":0}}}');
        INSERT INTO message VALUES ('msg_2','ses_1',1781494641355,1781494641355,'{"role":"assistant","providerID":"deepseek","modelID":"deepseek-v4-flash","tokens":{"total":8324,"input":229,"output":387,"reasoning":28,"cache":{"read":7680,"write":0}}}');
        INSERT INTO message VALUES ('msg_user','ses_1',1781494630000,1781494630000,'{"role":"user"}');
        INSERT INTO message VALUES ('msg_none','ses_1',1781494640000,1781494640000,'{"role":"assistant"}');
        """
        precondition(sqlite3_exec(handle, seed, nil, nil, nil) == SQLITE_OK, "灌数据失败")
        let rawRows = OpenCodeUsage.read(dbPath: dbPath)!
        precondition(rawRows["msg_1"]?.timing?.speed(output: 400, proxy: false) == 100, "SQLite created/completed timing")
        precondition(rawRows["msg_2"]?.timing == nil, "unfinished/old OpenCode records remain untimed")
        let collector = UsageHistory(home: root.path, opencodeDB: dbPath)
        collector.scanNowForTesting()
        var opencode = collector.snapshot().totals["OpenCode"]
        precondition(opencode?.ctx == 33_888 && opencode?.out == 815, "实际 \(String(describing: opencode))")
        precondition(opencode?.turns == 2 && opencode?.sessions == 1, "同一 session 的两条消息只算一个会话")
        precondition(opencode?.models["deepseek-v4-pro"]?.ctx == 25_979)
        precondition(collector.snapshot().error.isEmpty)
        try? FileManager.default.removeItem(atPath: dbPath)
        collector.scanNowForTesting()
        opencode = collector.snapshot().totals["OpenCode"]
        precondition(opencode?.turns == 2, "库被删也要保留已缓存历史")
        try? Data("这不是一个数据库".utf8).write(to: URL(fileURLWithPath: dbPath))
        collector.scanNowForTesting()
        precondition(collector.snapshot().totals["OpenCode"]?.turns == 2, "库读坏也要保留上次汇总")
    }

    PricingCatalog.normalizationSelfTest()
    // Domestic rows stay CNY for the recorded bill but become USD for API-equivalent totals.
    do {
        let cny = ProcessScanner.PriceTable(json: ["_currency": "CNY", "fixture-domestic": ["in": 7, "out": 14]])
        let engine = CostEngine(user: cny, catalog: PricingCatalog.builtin, usdPerCNY: 7)
        let recorded = engine.cost(model: "fixture-domestic", ctx: 1_000_000, cacheRead: 0, cacheWrite: 0, out: 0)!
        precondition(recorded.currency == "CNY" && abs(recorded.value - 7) < 1e-9)
        let equivalent = engine.equivalentCost(model: "fixture-domestic", ctx: 1_000_000, cacheRead: 0, cacheWrite: 0, out: 0)!
        precondition(equivalent.currency == "USD" && abs(equivalent.value - 1) < 1e-9)
        let noRate = CostEngine(user: cny, catalog: PricingCatalog.builtin)
        precondition(noRate.equivalentCost(model: "fixture-domestic", ctx: 1_000_000, cacheRead: 0, cacheWrite: 0, out: 0)?.currency == "CNY")
        // Provider-prefixed ids must still find a plain user row.
        let prefixed = ProcessScanner.PriceTable(json: ["_currency": "CNY", "deepseek-flash": ["in": 2, "out": 8]])
        precondition(prefixed.cost(model: "deepseek/deepseek-flash", ctx: 1_000_000, cacheRead: 0, cacheWrite: 0, out: 0) != nil,
                     "user price rows normalise provider prefixes")
        let glm = ProcessScanner.PriceTable(json: ["_currency": "USD", "glm-5.3": ["in": 8, "out": 28, "currency": "CNY"]])
        precondition(glm.currency(for: "zhipu/glm-5.3") == "CNY", "per-row currency follows the normalised model")
    }
    VM2APIQuota.selfTest()
    StatsTabView.selfTest()
    ExternalDiskMonitor.selfTest()
    OverviewMetricPresentation.selfTest()
    AccountQuotaRingPresentation.selfTest()
    SystemNetworkCounters.selfTest()
    CodexProcessMonitor.selfTest()
    AccountPresenceCollector.selfTest()
    AccountPresentation.selfTest()
    MoneyDisplay.selfTest()
    AccountUsage.selfTest()
    UsageHistory.accountingSelfTest()
    RemoteCollector.accountCollectorSelfTest()
    UsageHistory.historyCacheSelfTest()
    UsageHistory.performanceSelfTest()
    do {
        let success = PerformanceSample(source: "API", model: "fixture", timestamp: 0, context: 100, output: 100, cacheRead: 0,
                                        timing: PerformanceTiming(ttftMS: 500, status: 200))
        var failed = success
        failed.timing = PerformanceTiming(ttftMS: 10, status: 429)
        var cli = success
        cli.source = "Codex"
        cli.timing = PerformanceTiming(ttftMS: 1)
        precondition(PerformanceStats.ttft([success, failed, cli]) == 500, "TTFT excludes error responses and CLI records")
        precondition(PerformanceStats.ttft([failed, cli]) == nil, "missing successful proxy timing stays unavailable")
    }

    // 临时目录覆盖真实增量路径：重启、跨文件去重、追加半行、重写、模型成本重算。
    do {
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("vibedeck-history-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        func write(_ relative: String, _ text: String, append: Bool = false) throws {
            let url = root.appendingPathComponent(relative)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            if append {
                let handle = try FileHandle(forWritingTo: url); defer { try? handle.close() }
                try handle.seekToEnd(); try handle.write(contentsOf: Data(text.utf8))
            } else { try Data(text.utf8).write(to: url) }
        }
        func line(_ object: [String: Any]) throws -> String {
            String(decoding: try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]), as: UTF8.self) + "\n"
        }
        func claude(_ id: String, _ ts: String, _ input: Int, _ output: Int, read: Int = 0, cacheWrite: Int = 0) throws -> String {
            try line(["type": "assistant", "timestamp": ts, "requestId": id, "message": ["model": "fixture-priced", "usage": ["input_tokens": input, "cache_read_input_tokens": read, "cache_creation_input_tokens": cacheWrite, "output_tokens": output]]])
        }
        func codex(_ ts: String, total: [String: Int], last: [String: Int]? = nil) throws -> String {
            var info: [String: Any] = ["total_token_usage": total]
            if let last { info["last_token_usage"] = last }
            return try line(["type": "event_msg", "timestamp": ts, "payload": ["type": "token_count", "info": info]])
        }
        let before = ISO8601DateFormatter().string(from: Date(timeIntervalSinceNow: -600))
        let after = ISO8601DateFormatter().string(from: Date(timeIntervalSinceNow: -598))
        let ca = ".claude/projects/fixture/a.jsonl", cb = ".claude/projects/fixture/b.jsonl"
        let codexA = ".codex/sessions/2026/09/18/a.jsonl", codexB = ".codex/sessions/2026/09/18/b.jsonl"
        let request = try claude("fixture-1", before, 10, 6, read: 20, cacheWrite: 5)
        try write(ca, try claude("fixture-1", before, 10, 3, read: 20, cacheWrite: 5) + request + claude("fixture-2", after, 10, 4))
        try write(cb, request)
        let u1 = ["input_tokens": 100, "cached_input_tokens": 40, "output_tokens": 10]
        let u2 = ["input_tokens": 200, "cached_input_tokens": 80, "output_tokens": 20]
        let u3 = ["input_tokens": 240, "cached_input_tokens": 96, "output_tokens": 24]
        try write(codexA, try line(["type": "turn_context", "payload": ["model": "fixture-priced"]])
                  + codex(before, total: u1, last: u1) + codex(after, total: u2, last: u1)
                  + codex(after, total: u2, last: u1) + codex(after, total: u3)
                  + line(["type": "event_msg", "timestamp": after, "payload": ["type": "token_count", "info": NSNull()]]))
        try write(codexB, try codex(before, total: ["input_tokens": 50, "cached_input_tokens": 10, "output_tokens": 5])
                  + codex(after, total: ["input_tokens": 80, "cached_input_tokens": 16, "output_tokens": 8]))
        try write(".config/vibedeck/api-calls.jsonl", try line(["ts": after, "host": "example.test", "provider": "Fixture A", "model": "fixture-priced", "ctx": 30, "cache_read": 5, "out": 3])
                  + line(["ts": after, "host": "example.test", "provider": "Fixture B", "model": "fixture-unpriced", "ctx": 50, "cache_write": 10, "out": 4]))
        let collector = UsageHistory(home: root.path, opencodeDB: root.appendingPathComponent("no-opencode.db").path)
        collector.scanNowForTesting()
        var snap = collector.snapshot()
        precondition(snap.totals["Claude"]?.ctx == 45 && snap.totals["Claude"]?.out == 10 && snap.totals["Claude"]?.turns == 2 && snap.totals["Claude"]?.sessions == 2)
        precondition(snap.totals["Codex"]?.ctx == 320 && snap.totals["Codex"]?.out == 32 && snap.totals["Codex"]?.turns == 5 && snap.totals["Codex"]?.sessions == 2)
        precondition(snap.totals["API · Fixture A"]?.ctx == 30 && snap.totals["API · Fixture B"]?.ctx == 50)
        precondition(snap.costByCurrency.isEmpty && !snap.hasPriceTable && snap.error.isEmpty)
        let cacheURL = root.appendingPathComponent(".config/vibedeck/usage-daily.json")
        func checkCachePermissions() throws {
            let file = try FileManager.default.attributesOfItem(atPath: cacheURL.path)
            let dir = try FileManager.default.attributesOfItem(atPath: cacheURL.deletingLastPathComponent().path)
            precondition(file[.posixPermissions] as? Int == 0o600 && dir[.posixPermissions] as? Int == 0o700)
        }
        try checkCachePermissions()
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: cacheURL.path)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: cacheURL.deletingLastPathComponent().path)
        // 保存有节流，重启实例并追加空行才能触发真实写入，同时保持统计结果不变。
        try write(ca, "\n", append: true)
        UsageHistory(home: root.path, opencodeDB: root.appendingPathComponent("no-opencode.db").path).scanNowForTesting()
        try checkCachePermissions()
        let diskData = try Data(contentsOf: cacheURL)
        let envelope = try PropertyListSerialization.propertyList(from: diskData, options: [], format: nil) as! [String: Any]
        let payload = try ((envelope["archive"] as! Data) as NSData).decompressed(using: .lzfse) as Data
        let disk = try PropertyListSerialization.propertyList(from: payload, options: [], format: nil) as! [String: Any]
        let states = disk["files"] as! [String: [String: Any]]
        let codexSize = try Data(contentsOf: root.appendingPathComponent(codexA)).count
        let codexStates = states.filter { $0.key.hasSuffix("/" + codexA) }
        precondition(codexStates.count == 1 && (codexStates.first?.value["offset"] as? NSNumber)?.intValue == codexSize)
        // 人工测试价目表只作用于临时目录中的 fixture 模型，不提供任何生产默认价格。
        try write(".config/vibedeck/prices.json", try line(["_currency": "TEST", "fixture-priced": ["in": 1, "cache_read": 2, "cache_write": 3, "out": 4]]))
        collector.scanNowForTesting(); snap = collector.snapshot()
        precondition(abs((snap.costByCurrency["TEST"] ?? -1) - 0.000594) < 1e-10 && snap.unpricedModels == 2)
        try write(".config/vibedeck/prices.json", try line(["_currency": "TEST", "fixture-priced": ["in": 2, "cache_read": 4, "cache_write": 6, "out": 8]]))
        collector.scanNowForTesting()
        precondition(abs((collector.snapshot().costByCurrency["TEST"] ?? -1) - 0.001188) < 1e-10)
        let added = try claude("fixture-3", after, 7, 1)
        let split = added.index(added.startIndex, offsetBy: added.count / 2)
        try write(ca, String(added[..<split]), append: true)
        collector.scanNowForTesting()
        precondition(collector.snapshot().totals["Claude"]?.turns == 2, "半行不能提前计入")
        try write(ca, String(added[split...]), append: true)
        collector.scanNowForTesting()
        precondition(collector.snapshot().totals["Claude"]?.turns == 3)
        try write(cb, try claude("fixture-4", after, 10, 2))
        try write(ca, try claude("fixture-5", after, 3, 1))
        collector.scanNowForTesting(); snap = collector.snapshot()
        precondition(snap.totals["Claude"]?.turns == 2 && snap.totals["Claude"]?.ctx == 13, "重写必须撤销旧文件贡献")
        let restarted = UsageHistory(home: root.path, opencodeDB: root.appendingPathComponent("no-opencode.db").path)
        restarted.scanNowForTesting()
        precondition(restarted.snapshot().totals == snap.totals && restarted.snapshot().error.isEmpty)
    } catch { preconditionFailure("统计临时日志自测失败：\(error)") }

    // 内置价：归一化、最长前缀（gpt-5 不许抢 gpt-5.6-x）、别名、1h 缓存、长上下文整单升档、priority 明码价、用户价优先
    do {
        let cat = PricingCatalog.parse([
            "_asof": "2026-09-28", "_aliases": ["gpt-reserve": "gpt-5.6-luna"],
            "claude-opus-5": ["in": 5, "out": 25, "cr": 0.5, "cw": 6.25, "cw1h": 10],
            "gpt-6-astra": ["in": 10, "out": 50, "cr": 1, "cw": 12.5, "lc": ["threshold": 272000, "in": 20, "out": 75, "cr": 2, "cw": 25],
                            "pri": ["in": 20, "out": 100, "cr": 2], "fast": 2],
            "gpt-5": ["in": 1.25, "out": 10, "cr": 0.125],
            "gpt-5.6-luna": ["in": 0.2, "out": 1.2, "cr": 0.02],
        ])
        precondition(cat.asOf == "2026-09-28" && cat.entries.count == 4)
        precondition(PricingCatalog.normalize("anthropic/claude-opus-4.5-20251101[1m]") == "claude-opus-4-5", PricingCatalog.normalize("anthropic/claude-opus-4.5-20251101[1m]"))
        precondition(PricingCatalog.entry(for: "claude-opus-5-20260101", in: cat) != nil)
        precondition(PricingCatalog.entry(for: "gpt-5.6-sol", in: cat) == nil, "gpt-5 不许抢走 gpt-5.6-x")
        precondition(PricingCatalog.entry(for: "gpt-5-mini", in: cat) == nil, "独立模型不能借用同族价格")
        precondition(PricingCatalog.entry(for: "gpt-5-high", in: cat) == cat.entries["gpt-5"], "日志的推理档位后缀允许匹配")
        precondition(PricingCatalog.entry(for: "gpt-reserve", in: cat) == cat.entries["gpt-5.6-luna"])
        let opus = PricingCatalog.entry(for: "claude-opus-5", in: cat)!
        let c1 = PricingCatalog.cost(opus, ctx: 4_000_000, cacheRead: 2_000_000, cacheWrite: 1_000_000, cacheWrite1h: 400_000, out: 100_000)
        precondition(abs(c1 - 16.25) < 1e-9, "opus 1h 缓存算出 \(c1)")
        let astra = cat.entries["gpt-6-astra"]!
        precondition(abs(PricingCatalog.cost(astra, ctx: 100_000, cacheRead: 50_000, cacheWrite: 0, out: 10_000) - 1.05) < 1e-9)
        precondition(abs(PricingCatalog.cost(astra, ctx: 300_000, cacheRead: 100_000, cacheWrite: 0, out: 10_000) - 4.95) < 1e-9, "超过 272k 整单按长上下文价")
        precondition(abs(PricingCatalog.cost(astra, ctx: 100_000, cacheRead: 50_000, cacheWrite: 0, out: 10_000, tier: "priority") - 2.1) < 1e-9)
        let engine = CostEngine(user: ProcessScanner.PriceTable(json: ["_currency": "CNY", "gpt-6-astra": ["in": 1, "out": 1]]), catalog: cat)
        precondition(engine.cost(model: "gpt-6-astra", ctx: 1_000_000, cacheRead: 0, cacheWrite: 0, out: 0)?.currency == "CNY", "用户价优先")
        precondition(engine.cost(model: "claude-opus-5", ctx: 1_000_000, cacheRead: 0, cacheWrite: 0, out: 0)?.currency == "USD")
        precondition(engine.isPriced("chatgpt-web/pro") && engine.cost(model: "chatgpt-web/pro", ctx: 1_000_000, cacheRead: 0, cacheWrite: 0, out: 1_000)?.value == 0, "网页订阅记 0 成本")
        let builtinEngine = CostEngine(catalog: PricingCatalog.builtin)
        let g3 = builtinEngine.cost(model: "gemini-3-pro-high", ctx: 1_000_000, cacheRead: 0, cacheWrite: 0, out: 0)?.value ?? 0
        precondition(abs(g3 - 4.0) < 1e-9, "gemini-3-pro 超 200k 走长上下文价 $4/M")
        precondition(abs((builtinEngine.cost(model: "gemini-3-pro-preview", ctx: 100_000, cacheRead: 0, cacheWrite: 0, out: 100_000)?.value ?? 0) - 1.4) < 1e-9)
        precondition(engine.cost(model: "unknown-x", ctx: 1, cacheRead: 0, cacheWrite: 0, out: 1) == nil, "没价的模型不许估")
        precondition(!PricingCatalog.builtin.isEmpty, "内置价没打进 bundle（build.sh 要拷 prices.builtin.json）")
        precondition(PricingCatalog.entry(for: "gpt-6-sol") != nil && PricingCatalog.entry(for: "claude-opus-4-8") != nil)
        let sol61 = PricingCatalog.builtin.entries["gpt-6.1-sol"]!
        precondition(sol61.base.cacheRead == 0.1 && sol61.base.cacheWrite == 2.5)
        // GPT-6.1 Terra: $1 in / $0.05 cached / $1.25 cache write / $5 out, 2x input + 1.5x output over 272K.
        let terra61 = PricingCatalog.builtin.entries["gpt-6.1-terra"]!
        precondition(terra61.base.input == 1 && terra61.base.output == 5 && terra61.base.cacheRead == 0.05,
                     "gpt-6.1-terra 官方价")
        precondition(abs(PricingCatalog.cost(terra61, ctx: 100_000, cacheRead: 50_000, cacheWrite: 0, out: 10_000) - 0.1025) < 1e-9)
        precondition(abs(PricingCatalog.cost(terra61, ctx: 300_000, cacheRead: 100_000, cacheWrite: 0, out: 10_000) - 0.485) < 1e-9,
                     "gpt-6.1-terra 超 272k 整单按长上下文价")
        precondition(abs(PricingCatalog.cost(sol61, ctx: 272001, cacheRead: 100000, cacheWrite: 50000, out: 10000, tier: "fast") - 1.816008) < 1e-9)
        precondition(PricingCatalog.entry(for: "gpt-5.3-codex-spark") == nil)
        let opus55 = PricingCatalog.builtin.entries["claude-opus-5-5"]!
        let opusStandard = PricingCatalog.cost(opus55, ctx: 1_000_000, cacheRead: 300_000, cacheWrite: 200_000, cacheWrite1h: 100_000, out: 100_000)
        precondition(abs(PricingCatalog.cost(opus55, ctx: 1_000_000, cacheRead: 300_000, cacheWrite: 200_000, cacheWrite1h: 100_000, out: 100_000, tier: "fast") - opusStandard * 2) < 1e-9)
    }

    // 金额预测：作息曲线 + 余量法，本月 = 已花 + 今天预测 + 剩余天数 × 日均；历史不足时按近 1 小时速度
    do {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        let now = Date(timeIntervalSince1970: Fmt.parseISODate("2026-09-18T04:00:00Z")!)   // 本地 12:00
        let today = cal.startOfDay(for: now)
        func key(_ back: Int) -> String { UsageHistory.dayKey(timestamp: cal.date(byAdding: .day, value: -back, to: today)!.timeIntervalSince1970, timeZone: cal.timeZone) }
        var hourly: [String: [Double]] = [:]
        for back in 1...10 { hourly[key(back)] = (0..<24).map { (9...20).contains($0) ? 1.0 : 0 } }
        hourly[key(0)] = (0..<24).map { (9...11).contains($0) ? 1.0 : 0 }
        let f = UsageForecast.compute(hourly: hourly, lastHourCost: 1, currency: "USD", now: now, calendar: cal)
        precondition(abs(f.todaySoFar - 3) < 1e-9 && abs(f.todayProjected - 12) < 1e-6, "今天预测 \(f.todayProjected)")
        precondition(abs(f.todayLow - 12) < 1e-6 && abs(f.todayHigh - 12) < 1e-6)
        precondition(abs(f.monthProjected - 276) < 1e-6, "本月预测 \(f.monthProjected)")
        precondition(f.recentCosts.count == 14 && f.recentCosts.last == 3 && f.profileDays == 10)
        let thin = UsageForecast.compute(hourly: [key(0): hourly[key(0)]!], lastHourCost: 2, currency: "USD", now: now, calendar: cal)
        precondition(abs(thin.todayProjected - 5) < 1e-9 && thin.basis.contains("不足"))
        precondition(thin.monthConfidence == .insufficient && thin.historyDays == 0)
        let early = ISO8601DateFormatter().date(from: "2026-09-30T16:05:00Z")!
        var prior = Array(repeating: 0.0, count: 24); prior[23] = 254.89333333333335
        var current = Array(repeating: 0.0, count: 24); current[0] = 3.41
        let sparse = UsageForecast.compute(hourly: ["2026-09-30": prior, "2026-10-01": current], lastHourCost: 32.22, currency: "USD", now: early, calendar: cal)
        precondition(sparse.historyDays == 1 && sparse.monthConfidence == .insufficient)
        precondition(abs(sparse.todayProjected - 35.63) < 1e-9 && abs(sparse.monthProjected - 35.63) < 1e-9, "稀疏月初历史不外推整月")
        precondition(sparse.monthLow >= sparse.monthSoFar && sparse.monthHigh >= sparse.monthProjected)
        let t = now.timeIntervalSince1970
        let block = UsageForecast.currentBlock([.init(timestamp: t - 3 * 3600, cost: 1), .init(timestamp: t - 2 * 3600, cost: 1),
                                                .init(timestamp: t - 3600, cost: 1)], currency: "USD", now: t)!
        precondition(block.isActive && block.requests == 3 && abs(block.perHour - 1) < 1e-9 && abs(block.projected - 5) < 1e-9, "块 \(block)")
    }

    // 峰谷价：按配置时区、星期与例外日期，周末/国庆不能只按钟点计峰价。
    do {
        let table = ProcessScanner.PriceTable(json: [
            "_currency": "CNY", "_peak": ["tz": "Asia/Shanghai", "windows": ["09:00-12:00", "14:00-18:00"],
                                             "weekdays": [2, 3, 4, 5, 6], "excluded_dates": ["2026-10-01"]],
            "deepseek-flash": ["in": 2, "out": 8, "cache_read": 0.04, "offpeak": ["in": 1, "out": 4, "cache_read": 0.02]]
        ])
        func cost(_ iso: String) -> Double {
            table.cost(model: "deepseek-flash", ctx: 1_000_000, cacheRead: 500_000, cacheWrite: 0, out: 100_000,
                       at: ISO8601DateFormatter().date(from: iso))!
        }
        precondition(abs(cost("2026-09-30T02:00:00Z") - 1.82) < 1e-9, "工作日峰时")
        precondition(abs(cost("2026-10-01T02:00:00Z") - 0.91) < 1e-9, "节假日为空闲价")
        precondition(abs(cost("2026-10-04T02:00:00Z") - 0.91) < 1e-9, "周末为空闲价")
        precondition(abs(cost("2026-10-08T02:00:00Z") - 1.82) < 1e-9, "例外日之后恢复工作日峰价")
    }

    // 降智：模型比较（移植 is-gpt-nerfed）+ 真实路径扫描临时日志
    do {
        precondition(NerfDetector.compare("gpt-6-astra", "gpt-5.6-sol").direction == "downgrade")
        precondition(NerfDetector.compare("gpt-5.6-sol", "gpt-6-sol").direction == "upgrade")
        precondition(NerfDetector.compare("claude-opus-4-8", "claude-sonnet-5").direction == "downgrade", "Claude 先比档位")
        precondition(NerfDetector.compare("gpt-6-sol", "gpt-reserve", hidden: ["gpt-reserve"]).direction == "downgrade")
        precondition(NerfDetector.compare("gpt-5.4", "gpt-5.4-mini").direction == "downgrade")
        let v = NerfDetector.modelVersion("claude-sonnet-4-5-20250929")
        precondition(v?.0 == 4 && v?.1 == 5)
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("vibedeck-nerf-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let iso = ISO8601DateFormatter()
        let ts = iso.string(from: Date(timeIntervalSinceNow: -600))
        func lines(_ rows: [[String: Any]]) -> Data {
            Data((rows.map { String(decoding: try! JSONSerialization.data(withJSONObject: $0), as: UTF8.self) }.joined(separator: "\n") + "\n").utf8)
        }
        let codexURL = root.appendingPathComponent(".codex/sessions/2026/09/28/rollout-fixture.jsonl")
        try? FileManager.default.createDirectory(at: codexURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? lines([
            ["type": "session_meta", "timestamp": ts, "payload": ["cwd": "/tmp/fixture-proj"]],
            ["type": "turn_context", "timestamp": ts, "payload": ["model": "gpt-6-astra", "collaboration_mode": ["settings": ["reasoning_effort": "xhigh"]]]],
            ["type": "event_msg", "timestamp": ts, "payload": ["type": "token_count", "info": ["model_context_window": 490200]]],
            ["type": "turn_context", "timestamp": ts, "payload": ["model": "gpt-5.6-sol", "collaboration_mode": ["settings": ["reasoning_effort": "medium"]]]],
            ["type": "event_msg", "timestamp": ts, "payload": ["type": "token_count", "info": ["model_context_window": 258400]]],
        ]).write(to: codexURL)
        let claudeURL = root.appendingPathComponent(".claude/projects/p/s.jsonl")
        try? FileManager.default.createDirectory(at: claudeURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? lines([
            ["type": "assistant", "timestamp": ts, "message": ["model": "claude-opus-5"]],
            ["type": "assistant", "timestamp": ts, "message": ["model": "claude-sonnet-5"]],
            ["type": "user", "timestamp": ts, "message": ["content": "<command-name>/model</command-name>"]],
            ["type": "assistant", "timestamp": ts, "message": ["model": "claude-opus-5"]],
            ["type": "assistant", "timestamp": ts, "isSidechain": true, "message": ["model": "claude-haiku-4-5"]],
        ]).write(to: claudeURL)
        let r = NerfDetector(home: root.path).refreshNow()
        let kinds = Set(r.findings.map { $0.id.components(separatedBy: "|").dropFirst().first ?? "" })
        precondition(r.status == .alert, "应判为疑似降智：\(r.findings.map { $0.title })")
        precondition(kinds.isSuperset(of: ["silent_model_change", "silent_effort_change", "context_window_change", "claude_model"]), "\(kinds)")
        precondition(r.findings.filter { $0.source == "Claude" && $0.severity == .hard }.count == 1, "/model 之后的切换只算提示，子代理不算")
        precondition(r.currentModels["Codex"] == "gpt-5.6-sol · medium")
    }

    // 远程逐条记录：解析、来源带设备名、id 加种类前缀、压缩往返；设备作用域 & 挂载配置
    do {
        let jsonl = """
        {"k":"claude","id":"r1","t":1790000000,"m":"claude-opus-5","in":35,"cr":20,"cw":5,"c1":5,"out":100,"th":0,"s":"s1","seconds":2.5}
        {"k":"codex","id":"resp_1","t":1790000001,"m":"gpt-6-sol","in":100,"cr":40,"cw":0,"out":10,"th":2,"s":"rollout-a.jsonl","tier":"priority"}
        坏行
        {"__ok__":true,"count":2,"max_mtime":1790000000123}
        """
        let parsed = RemoteCollector.parseCLIRecords(jsonl: jsonl, host: "wsl")
        precondition(parsed.ok && parsed.records.count == 2 && parsed.maxMtime == 1_790_000_000_123)
        precondition(parsed.records.contains { $0.source == "Claude · wsl" && $0.cw1h == 5 && $0.id == "claude:r1" })
        precondition(parsed.records.contains { $0.source == "Codex · wsl" && $0.tier == "priority" && $0.session == "rollout-a.jsonl" })
        precondition(parsed.records.first { $0.id == "claude:r1" }?.timing?.speed(output: 100, proxy: false) == 40)
        precondition(parsed.records.first { $0.id == "codex:resp_1" }?.timing == nil)
        let invalid = RemoteCollector.parseCLIRecords(jsonl: jsonl.replacingOccurrences(of: "\"seconds\":2.5", with: "\"seconds\":true"), host: "wsl")
        precondition(invalid.records.first { $0.id == "claude:r1" }?.timing == nil)
        let blob = try (Data(jsonl.utf8) as NSData).compressed(using: .zlib) as Data
        precondition(RemoteCollector.inflate(blob.base64EncodedString()) == jsonl, "压缩往返")
        precondition(RemoteCollector.inflate("{\"a\":1}") == "{\"a\":1}")
        precondition(DeviceScope.includes(source: "Claude · wsl", scope: .remote("wsl"), hosts: ["wsl"]))
        precondition(!DeviceScope.includes(source: "Codex · wsl", scope: .local, hosts: ["wsl"]))
        precondition(DeviceScope.includes(source: "API · GLM", scope: .local, hosts: ["wsl"]))
        precondition(UsageHistory.device(of: "OpenCode · gpu") == "gpu" && UsageHistory.device(of: "API · GLM") == nil && UsageHistory.cli(of: "Codex · wsl") == "Codex")
        let mounts = UsageHistory.parseMountRoots("wsl=/Volumes/w/home/me; /Volumes/lab ;bad label=/x")
        precondition(mounts.map { $0.label } == ["wsl", "lab"] && mounts.first?.path == "/Volumes/w/home/me", "\(mounts)")
    } catch { preconditionFailure("远程记录自测失败：\(error)") }

    // 新口径：token_usage_record（response_id 去重）+ priority 档 + 归档副本只算一次 + Claude 1h 缓存 + 内置价
    do {
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("vibedeck-cost-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        func put(_ relative: String, _ rows: [[String: Any]]) throws {
            let url = root.appendingPathComponent(relative)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            let text = try rows.map { String(decoding: try JSONSerialization.data(withJSONObject: $0, options: [.sortedKeys]), as: UTF8.self) }.joined(separator: "\n") + "\n"
            try Data(text.utf8).write(to: url)
        }
        let ts = ISO8601DateFormatter().string(from: Date(timeIntervalSinceNow: -300))
        func u(_ i: Int, _ c: Int, _ o: Int) -> [String: Any] { ["input_tokens": i, "cached_input_tokens": c, "cache_write_input_tokens": 0, "output_tokens": o, "reasoning_output_tokens": 0] }
        let rollout: [[String: Any]] = [
            ["type": "turn_context", "timestamp": ts, "payload": ["model": "gpt-6-astra"]],
            ["type": "event_msg", "timestamp": ts, "payload": ["type": "thread_settings_applied", "thread_settings": ["service_tier": "priority"]]],
            ["type": "token_usage_record", "timestamp": ts, "payload": ["response_id": "resp_1", "usage": u(100, 40, 10)]],
            ["type": "event_msg", "timestamp": ts, "payload": ["type": "token_count", "info": ["total_token_usage": u(100, 40, 10), "last_token_usage": u(100, 40, 10)]]],
            ["type": "token_usage_record", "timestamp": ts, "payload": ["response_id": "resp_2", "usage": u(50, 10, 5)]],
            ["type": "event_msg", "timestamp": ts, "payload": ["type": "token_count", "info": ["total_token_usage": u(150, 50, 15), "last_token_usage": u(50, 10, 5)]]],
        ]
        try put(".codex/sessions/2026/09/18/rollout-x.jsonl", rollout)
        try put(".codex/archived_sessions/rollout-x.jsonl", rollout)
        try put(".claude/projects/p/a.jsonl", [["type": "assistant", "timestamp": ts, "requestId": "q1",
            "message": ["model": "claude-opus-5", "usage": ["input_tokens": 10, "cache_read_input_tokens": 20, "cache_creation_input_tokens": 5,
                                                         "output_tokens": 9, "cache_creation": ["ephemeral_1h_input_tokens": 5]]]]])
        let cat = PricingCatalog.parse(["_asof": "fixture",
            "claude-opus-5": ["in": 5, "out": 25, "cr": 0.5, "cw": 6.25, "cw1h": 10],
            "gpt-6-astra": ["in": 10, "out": 50, "cr": 1, "pri": ["in": 20, "out": 100, "cr": 2]]])
        let collector = UsageHistory(home: root.path, opencodeDB: root.appendingPathComponent("none.db").path, catalog: cat)
        collector.scanNowForTesting()
        let snap = collector.snapshot()
        precondition(snap.totals["Codex"]?.turns == 2 && snap.totals["Codex"]?.ctx == 150, "Codex \(String(describing: snap.totals["Codex"]))")
        precondition(snap.totals["Claude"]?.turns == 1)
        precondition(abs((snap.costBySource["Codex"]?["USD"] ?? -1) - 0.0036) < 1e-12, "priority 价 \(snap.costBySource)")
        precondition(abs((snap.costBySource["Claude"]?["USD"] ?? -1) - 0.000335) < 1e-12, "1h 缓存价 \(snap.costBySource)")
        precondition(!snap.hasPriceTable && snap.builtinPriceAsOf == "fixture" && snap.primaryCurrency == "USD")
        precondition(abs((snap.forecastsByDevice["local"]?["USD"]?.recentCosts.reduce(0, +) ?? -1) - 0.003935) < 1e-12)
        precondition(snap.forecastsByDevice["remote:wsl"] == nil, "本机预测不会伪造远程设备数据")
    } catch { preconditionFailure("新口径自测失败：\(error)") }

    // 历史记录 priority → default：修改真实 prices.json 后重算两档，token 与请求数保持不变。
    do {
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("vibedeck-custom-fast-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        func put(_ relative: String, _ rows: [[String: Any]]) throws {
            let url = root.appendingPathComponent(relative)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            let text = try rows.map { String(decoding: try JSONSerialization.data(withJSONObject: $0, options: [.sortedKeys]), as: UTF8.self) }.joined(separator: "\n") + "\n"
            try Data(text.utf8).write(to: url)
        }
        let ts = ISO8601DateFormatter().string(from: Date(timeIntervalSinceNow: -300))
        func usage(_ i: Int, _ c: Int, _ o: Int) -> [String: Any] {
            ["input_tokens": i, "cached_input_tokens": c, "output_tokens": o]
        }
        try put(".codex/sessions/2026/09/18/custom-fast.jsonl", [
            ["type": "turn_context", "timestamp": ts, "payload": ["model": "gpt-6-astra"]],
            ["type": "event_msg", "timestamp": ts, "payload": ["type": "thread_settings_applied", "thread_settings": ["service_tier": "priority"]]],
            ["type": "token_usage_record", "timestamp": ts, "payload": ["response_id": "fast", "usage": usage(100, 40, 10)]],
            ["type": "event_msg", "timestamp": ts, "payload": ["type": "thread_settings_applied", "thread_settings": ["service_tier": "default"]]],
            ["type": "token_usage_record", "timestamp": ts, "payload": ["response_id": "standard", "usage": usage(50, 10, 5)]],
        ])
        let pricesPath = ".config/vibedeck/prices.json"
        var price: [String: Any] = ["in": 1, "cache_read": 0.1, "out": 5]
        try put(pricesPath, [["_currency": "TEST", "gpt-6-astra": price]])
        let collector = UsageHistory(home: root.path, opencodeDB: root.appendingPathComponent("none.db").path)
        collector.scanNowForTesting()
        let before = collector.snapshot()
        precondition(before.totals["Codex"]?.turns == 2 && before.totals["Codex"]?.ctx == 150 && before.totals["Codex"]?.out == 15)
        precondition(abs((before.costBySource["Codex"]?["TEST"] ?? -1) - 0.00018) < 1e-12, "旧覆盖价保持最终价")
        price["fast_multiplier"] = 2
        try put(pricesPath, [["_currency": "TEST", "gpt-6-astra": price]])
        let json = try JSONSerialization.jsonObject(with: Data(contentsOf: root.appendingPathComponent(pricesPath))) as! [String: Any]
        precondition(ProcessScanner.PriceTable(json: json).rows["gpt-6-astra"]?.fastMultiplier == 2)
        collector.scanNowForTesting()
        let after = collector.snapshot()
        precondition(after.totals == before.totals, "价格重算不能改变 token 或请求数")
        // priority: (60×1 + 40×0.1 + 10×5)×2；default: 40×1 + 10×0.1 + 5×5。
        precondition(abs((after.costBySource["Codex"]?["TEST"] ?? -1) - 0.000294) < 1e-12, "只有 priority 记录加价一次")
        collector.scanNowForTesting()
        precondition(collector.snapshot().totals == after.totals && collector.snapshot().costBySource == after.costBySource, "再次扫描不能重复加价")
    } catch { preconditionFailure("历史自定义 Fast 价自测失败：\(error)") }

    NetworkScanner.shared.start()
    UsageHistory.shared.start()

    let t0 = Date()
    let r = ProcessScanner.shared.scan(refreshRemote: false)
    let t1 = Date()
    precondition(r.capturedAt >= t0.timeIntervalSince1970 && r.capturedAt <= t1.timeIntervalSince1970, "Completed reports need a current publication timestamp")
    print(String(format: "scan 耗时 %.0f ms", t1.timeIntervalSince(t0) * 1000))
    print(String(format: "内存 可用%d%%  已用 %.1f/%.1f GB  swap %.2f GB  压缩 %.2f GB", r.freePercentage, r.usedMemoryGB, r.totalMemoryGB, r.swapUsedGB, r.compressorGB))
    let npxSummary = r.npxCacheKnown ? String(format: "%.0f MB", r.npxCacheMB) : (r.npxCachePending ? "计算中" : "未知")
    print(String(format: "磁盘 剩余 %.1f/%.1f GB  负载 %.2f  NPX %@  MCP %d 进程 %.0f MB", r.diskFreeGB, r.diskTotalGB, r.loadAvg1m, npxSummary, r.activeMCPProcessCount, r.activeMCPTotalMemMB))
    print("孤儿 \(r.totalOrphanCount) 个 \(Int(r.totalOrphanMemMB)) MB: " + r.orphanedGroups.map { "\($0.serviceName)x\($0.processCount)" }.joined(separator: ", "))
    if !r.orphans.isEmpty || !r.protected.isEmpty {
        print("--- 会被清理的（逐条）---")
        for o in r.orphans { print(String(format: "  pid %-7d %5.0f MB  %@", o.pid, o.memMB, String(o.cmd.prefix(90)))) }
        print("--- 规则放过的（原因）---")
        for p in r.protected { print(String(format: "  pid %-7d %5.0f MB  [%@]  %@", p.pid, p.memMB, p.reason, String(p.cmd.prefix(70)))) }
    }
    if r.diskStatsKnown {
        print(String(format: "--- 磁盘：最近统计 AI 工具目录合计 %.2f GB，可清理（%d 天前的会话记录）%.2f GB ---",
                     r.diskTotalAIGB, ProcessScanner.shared.logRetentionDays, r.purgeableMB / 1024))
    } else {
        print(r.diskStatsPending ? "--- 磁盘：后台计算中 ---" : "--- 磁盘：统计暂不可用 ---")
    }
    for d in r.disk {
        print(String(format: "  %@ %-16@ %7.0f MB (%d 文件)%@  %@", d.purgeable ? "🧹" : "🔒", d.label, d.totalMB, d.files,
                     d.purgeable ? String(format: "  其中旧 %.0f MB/%d 个", d.oldMB, d.oldFiles) : "", d.note))
    }
    print("--- 压力信号（图标画第一条）---")
    for s in r.pressures.prefix(8) {
        print(String(format: "  %-16@ %3d%%  线 %d/%d  margin %+d  level %d  %@", s.short, s.pct, s.warn, s.crit, s.margin, s.level, s.detail))
    }
    print("--- 平台 ---")
    func w(_ label: String, _ q: QuotaWindow?) -> String {
        guard let q = q else { return "" }
        let reset = Fmt.countdown(to: q.resetsAt, now: now) ?? "?"
        let age = q.ageSeconds(now: now).map { Fmt.ago($0) } ?? "?"
        let burn = q.burn(now: now).map {
            String(format: ", %.1f%%/h→重置时 %d%%%@", $0.pctPerHour, $0.projectedAtReset,
                   $0.exhaustAt.flatMap { Fmt.countdown(to: $0, now: now) }.map { " ⚡\($0)后打满" } ?? "")
        } ?? ""
        return "  \(label)=\(q.effectivePct(now: now))%(raw \(q.usedPct), 重置 \(reset), 采集 \(age)\(burn))"
    }
    for l in r.detectedLLMs {
        print("\(l.isRunning ? "●" : "○") \(l.name) [\(l.tier)] \(l.detail)" + w("5H", l.fiveHour) + w("W", l.sevenDay) + w("\(l.secondaryPoolName)5H", l.secondaryFiveHour) + w("\(l.secondaryPoolName)W", l.secondarySevenDay) + (l.hasQuota ? "" : "  | \(l.quotaSubtitle)"))
    }
    let rs = ProcessScanner.shared.codexRemoteStatus()
    print(rs.hosts.isEmpty ? "Codex 远程：未配置" : "Codex 远程 \(rs.hosts.joined(separator: ", ")): \(rs.ok ? "已连上" : "未连上") · \(rs.ageSeconds)s 前拉取")
    let a = r.api
    let cov = a.coverage
    print("--- 记账覆盖 \(cov.proxiedCount)/\(cov.entries.count) 处走代理 ---")
    for e in cov.entries { print("  \(e.proxied ? "✓" : "✗") \(e.name) → \(e.host)  (\(e.file):\(e.line))") }
    print("--- API 代理 --- 安装=\(a.installed) 运行=\(a.running) 端口=\(a.port) 启动后调用=\(a.callsSinceStart)")
    print("  价目表: " + (a.hasPriceTable ? "已配置 \(a.priceAsOf)" : "未配置（~/.config/vibedeck/prices.json）"))
    for p in a.providers {
        print("  \(p.provider) [\(p.host)] 今日 \(p.calls) 次 ctx \(p.ctx) cache \(p.cacheRead) out \(p.out) think \(p.think) 模型 \(p.models.joined(separator: ",")) \(p.plan) \(p.balanceText) \(p.fiveHour.map { "5H \($0.usedPct)%" } ?? "") \(p.sevenDay.map { "W \($0.usedPct)%" } ?? "") \(p.monthly.map { "M \($0.usedPct)%" } ?? "") \(p.quotaError)")
        print(String(format: "    延迟 p50 %@ p95 %@ 最慢 %@ · 错误 %d(%.1f%%) 429 %d · 花费 %@ · key %@",
                     Fmt.ms(p.p50ms), Fmt.ms(p.p95ms), Fmt.ms(p.maxms), p.errors, p.errorRate, p.count429,
                     p.cost.isEmpty ? "—" : Fmt.money(p.cost),
                     p.keys.map { "\($0.fingerprint):\($0.calls)" }.joined(separator: " ")))
        if let hw = p.headerWindow { print("    限流头: \(p.headerLabel) 已用 \(hw.usedPct)% 重置 \(Fmt.countdown(to: hw.resetsAt, now: now) ?? "?")") }
        if p.quotaIsEstimate { print("    额度=估算 · \(p.estimateNote) · 上限 \(p.planLimitText)") }
    }
    print("--- Token ---")
    let t = r.tokens
    print(String(format: "今日 %d 次调用  上下文 %lld  缓存读 %lld  命中 %.1f%%  输出 %lld  思考 %lld", t.todayTurns, t.todayContext, t.todayCacheRead, t.todayCacheHitRate, t.todayOutput, t.todayThinking))
    for i in t.recentInteractions {
        print(String(format: "  %@ %@  ctx %d  out %d  think %d  hit %.1f%%  [%@]", Fmt.modelDisplayName(i.model), Fmt.ago(Int(now - i.timestamp)), i.contextTokens, i.outputTokens, i.thinkingTokens, i.cacheHitRate, i.id))
    }
    print("--- 今日按项目归因 ---")
    for p in t.todayByProject.prefix(8) {
        print(String(format: "  %-28@ %5d 轮  ctx %-10lld out %-8lld  [%@]", p.name, p.turns, p.ctx, p.out, p.clis.joined(separator: "+")))
    }
    print("--- 各 CLI 今日用量 ---")
    for u in r.cliUsage {
        if u.hasTokens {
            print(String(format: "  %@: ctx %lld  cache %lld  out %lld  think %lld  %d 次  命中 %.1f%%", u.name, u.ctx, u.cacheRead, u.out, u.think, u.requests, u.cacheHitRate))
        } else {
            print("  \(u.name): \(u.turns) 轮 · \(u.note)")
        }
    }

    let t2 = Date()
    _ = ProcessScanner.shared.scanTokens()
    _ = ProcessScanner.shared.scanActiveLLMs()
    print(String(format: "二次轻量刷新耗时 %.0f ms (ticker 每秒跑的就是这个)", Date().timeIntervalSince(t2) * 1000))
    let historyDeadline = Date().addingTimeInterval(600)
    var progressAt = Date.distantPast
    while UsageHistory.shared.snapshot().capturedAt == 0 || NetworkScanner.shared.snapshot().capturedAt == 0 {
        precondition(Date() < historyDeadline, "后台首次采集超时，不能把未完成汇总标为通过")
        if Date().timeIntervalSince(progressAt) > 15 {
            let progress = UsageHistory.shared.snapshot()
            print("历史汇总进度：\(progress.processedFiles)/\(progress.totalFiles) 文件")
            progressAt = Date()
        }
        RunLoop.current.run(until: Date().addingTimeInterval(0.1))
    }
    func maskedIP(_ ip: String) -> String {
        if ip.contains(":") { return ip.split(separator: ":").prefix(2).joined(separator: ":") + ":x:x" }
        let parts = ip.split(separator: ".")
        return parts.count == 4 ? parts.prefix(2).joined(separator: ".") + ".x.x" : "查不到"
    }
    precondition(maskedIP("192.0.2.7") == "192.0.x.x")
    let network = NetworkScanner.shared.snapshot()
    print("--- 网络 ---")
    for item in network.aiExits where !item.isGemini {
        if item.error.isEmpty {
            print("\(item.name): \(maskedIP(item.ip)) · \(item.loc) · \(item.colo) · \(item.latencyMS)ms")
        } else { print("\(item.name): 查不到 · \(item.error)") }
    }
    let gemini = network.proxy.connections.first { $0.name == "Gemini" }
    print("Gemini: " + (!network.proxy.error.isEmpty ? "查不到出口：代理连接表不可用" : ((gemini?.count ?? 0) > 0 ? "\(gemini!.count) 个活动连接 · 出站链路 \(gemini!.chains.count) 条" : "无活动连接，查不到出口")))
    print("代理内核: " + (network.proxy.error.isEmpty ? "\(network.proxy.version) · \(network.proxy.groups.count) 个分组" : network.proxy.error))
    print("本机: \(network.local.interfaceName.isEmpty ? "查不到接口" : network.local.interfaceName) · 网关 \(maskedIP(network.local.gateway)) · IPv4 \(maskedIP(network.local.ipv4))")
    print("IPv6: \(network.leak.ipv6Message)" + (network.leak.ipv6Country.isEmpty ? "" : " · \(network.leak.ipv6Country)"))
    print("DNS: \(network.leak.dnsVerdict.rawValue)")
    let history = UsageHistory.shared.snapshot()
    print(L("--- 速度 ---", "--- Speed ---"))
    let speedGroups = Dictionary(grouping: history.performance.filter { $0.speed != nil }, by: { $0.source + " · " + $0.model })
    for key in speedGroups.keys.sorted() {
        let samples = speedGroups[key]!
        let hour = samples.filter { $0.timestamp >= now - 3600 }
        let today = samples.filter { UsageHistory.dayKey(timestamp: $0.timestamp) == UsageHistory.dayKey(timestamp: now) }
        let estimate = UsageHistory.isProxySource(samples[0].source) ? "" : L(" · 估算", " · estimated")
        print(String(format: "  %@: p50 %.1f tok/s · p90 %.1f · n=%d%@ · 1h p50 %@ · today p50 %@", key,
                     PerformanceStats.speed(samples) ?? 0, PerformanceStats.speed(samples, percentile: 0.9) ?? 0, samples.count, estimate,
                     PerformanceStats.speed(hour).map { String(format: "%.1f", $0) } ?? "—",
                     PerformanceStats.speed(today).map { String(format: "%.1f", $0) } ?? "—"))
    }
    print("--- 统计 ---")
    print("已处理 \(history.processedFiles)/\(history.totalFiles) 文件 · 自 \(history.earliestDate ?? "查不到最早日期") · \(history.activeDays) 个活跃日")
    print("累计 token \(history.tokenTotal) · 输入 \(history.ctx) · 缓存读 \(history.cacheRead) · 输出 \(history.aggregate.out)")
    print("缓存命中率 " + (history.cacheHitRate.map { String(format: "%.2f%%", $0 * 100) } ?? "查不到：无输入用量"))
    for source in ["Claude", "Codex", "OpenCode"] {
        if let total = history.totals[source] { print("\(source): \(total.tokenTotal) token · \(total.turns) 请求 · \(total.sessions) 会话") }
        else { print("\(source): 未检测到有效用量记录") }
    }
    for source in history.totals.keys.filter({ $0.hasPrefix("OpenCode · ") }).sorted() {
        if let total = history.totals[source] { print("\(source): \(total.tokenTotal) token · \(total.turns) 请求 · \(total.sessions) 会话") }
    }
    print("API 上游 \(history.totals.keys.filter { $0.hasPrefix("API · ") }.count) 个 · 累计差口径 \(history.cumulativeTurns) 次 · 跳过不完整记录 \(history.skippedRecords) 条")
    print("API 等价成本: " + (history.hasAnyPricing ? (history.costByCurrency.isEmpty ? "未定价" : Fmt.money(history.costByCurrency)) + (history.unpricedModels > 0 ? " · 未定价：\(history.unpricedNames.prefix(6).joined(separator: ", "))" : "") : "未配置价目表"))
    if let f = history.forecast {
        print(String(format: "预测(%@): 今天 %.2f → 预计 %.2f [%.2f, %.2f] · 近1h %.2f · 本月 %.2f → 预计 %.2f · %@", f.currency, f.todaySoFar, f.todayProjected, f.todayLow, f.todayHigh, f.lastHourCost, f.monthSoFar, f.monthProjected, f.basis))
    }
    for (source, t) in history.todayBySource.sorted(by: { $0.key < $1.key }) {
        print("  今日 \(source): \(t.turns) 次 · \(Fmt.tokens(t.tokenTotal)) token · " + Fmt.money(history.todayCostBySource[source] ?? [:]))
    }
    if let b = history.claudeBlock { print(String(format: "Claude 5h 块: %.2f · %.2f/h · 预计 %.2f · active=%d", b.cost, b.perHour, b.projected, b.isActive ? 1 : 0)) }
    let health = NerfDetector.shared.refreshNow(history: history)
    print("降智检测: \(health.status) · \(health.headline) · 会话 \(health.sessionsScanned) 轮 \(health.turnsScanned) · 当前 \(health.currentModels)")
    for f in health.findings.prefix(8) { print("  [\(f.severity)] \(f.source) \(f.title) · \(f.detail) · \(f.session)") }
    if !history.error.isEmpty { print("汇总说明：\(history.error)") }

    // 1) AgyUsage transcript.jsonl parser
    do {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("vg-agy-test-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: tmp) }
        let tx = tmp.appendingPathComponent(".gemini/antigravity-cli/brain/conv-1/.system_generated/logs/transcript.jsonl")
        try! FileManager.default.createDirectory(at: tx.deletingLastPathComponent(), withIntermediateDirectories: true)
        let lines = [
            "{\"step_index\":1,\"created_at\":\"2026-11-23T03:00:00Z\",\"model\":\"gemini-4-hydrogen-high\",\"input_tokens\":1200,\"cache_read_tokens\":800,\"output_tokens\":150}",
            "{\"step_index\":2,\"created_at\":\"2026-11-23T03:01:00Z\",\"model\":\"gemini-4-hydrogen-high\",\"input_tokens\":0,\"cache_read_tokens\":0,\"output_tokens\":0}"
        ].joined(separator: "\n")
        try! Data(lines.utf8).write(to: tx)
        let found = AgyUsage.files(home: tmp.path)
        precondition(found.count == 1 && found[0] == tx.path)
        let recs = AgyUsage.records(path: tx.path, source: "Antigravity")
        precondition(recs.count == 1)
        let r = recs["agy:conv-1:1"]!
        precondition(r.source == "Antigravity" && r.model == "gemini-4-hydrogen-high" && r.session == "conv-1")
        precondition(r.usage.ctx == 2000 && r.usage.cacheRead == 800 && r.usage.out == 150)
    }

    // 2) OrcaMonitor pure snapshot parser & dismissal (including null orcaSessionId fallback)
    do {
        let nowTS: TimeInterval = 1_795_400_000
        let agentsJSON = """
        {"ok":true,"result":{"agents":[
          {"orcaSessionId":"s1","agent":"antigravity","state":"working","worktreeId":"wt1","paneKey":"t1:l1","workspace":"SpliceKV","repo":"SpliceKV","title":"轮次外壳","updatedAt":1795400000000},
          {"orcaSessionId":null,"agent":"dsh-tui","state":"working","worktreeId":"wt1b","paneKey":"t2:l2","workspace":"DSH","repo":"dsh","title":"No UUID agent","updatedAt":1795399950000},
          {"orcaSessionId":"s2","agent":"claude","state":"waiting","worktreeId":"wt2","paneKey":"t3:l3","workspace":"DSE","repo":"dse_harness","title":"Permission prompt","lastAssistantMessage":"Allow rm?","updatedAt":1795399900000},
          {"orcaSessionId":"s3","agent":"codex","state":"done","worktreeId":"wt3","paneKey":"t4:l4","workspace":"DiagRTL","repo":"DiagRTL","title":"Review done","lastAssistantMessage":"All tests pass","updatedAt":1795399800000}
        ]}}
        """.data(using: .utf8)
        let wtJSON = """
        {"ok":true,"result":{"worktrees":[
          {"worktreeId":"wt3","displayName":"DiagRTL","repo":"DiagRTL","isArchived":false,"unread":true,"lastActivityAt":1795399800000,"agents":[{"orcaSessionId":"s3","state":"done"}]},
          {"worktreeId":"wt-empty","displayName":"Old","repo":"old","isArchived":false,"unread":true,"lastActivityAt":1795300000000,"agents":[]}
        ]}}
        """.data(using: .utf8)
        let inboxJSON = """
        {"ok":true,"result":{"messages":[
          {"id":"m1","type":"question","from":"orca_session_id:s1","subject":"L3 审批","handled":false,"body":"是否合入主干？"},
          {"id":"m2","type":"question","from":"orca_session_id:s1","subject":"已处理","handled":true,"body":"old"}
        ]}}
        """.data(using: .utf8)
        let parsed = OrcaMonitor.parseSnapshot(agentListJSON: agentsJSON, worktreePSJSON: wtJSON, inboxJSON: inboxJSON, dismissed: [:], now: nowTS)
        precondition(parsed.reachable && parsed.runningCount == 2 && parsed.running[0].id == "s1" && parsed.running[1].id == "t2:l2")
        precondition(parsed.pendingCount == 3 && parsed.urgentCount == 2)
        precondition(parsed.pending[0].kind == .approval && parsed.pending[1].kind == .inbox && parsed.pending[2].kind == .unread)
        let afterDismiss = OrcaMonitor.parseSnapshot(agentListJSON: agentsJSON, worktreePSJSON: wtJSON, inboxJSON: inboxJSON, dismissed: ["unread:wt3": 1_795_399_800], now: nowTS)
        precondition(afterDismiss.pendingCount == 2)
    }

    // 2b) OrcaMonitor agy-rounds / bg.py / multipool_swarm / WSL multi-source merge & silence detection
    do {
        let nowTS: TimeInterval = 1_795_420_000
        let fm = FileManager.default
        let fxRoot = (NSTemporaryDirectory() as NSString).appendingPathComponent("vg-agy-selftest-\(ProcessInfo.processInfo.processIdentifier)")
        try? fm.removeItem(atPath: fxRoot)
        defer { try? fm.removeItem(atPath: fxRoot) }

        let skvDir = (fxRoot as NSString).appendingPathComponent("run/SpliceKV")
        let skvJobs = (skvDir as NSString).appendingPathComponent("jobs")
        let swarmDir = (fxRoot as NSString).appendingPathComponent("swarms/skv-c-line")
        let blockedSwarmDir = (fxRoot as NSString).appendingPathComponent("swarms/skv-blocked")
        try! fm.createDirectory(atPath: skvJobs, withIntermediateDirectories: true)
        try! fm.createDirectory(atPath: swarmDir, withIntermediateDirectories: true)
        try! fm.createDirectory(atPath: blockedSwarmDir, withIntermediateDirectories: true)

        let myPID = Int(getpid())
        try! "{\"SpliceKV\":{\"terminal\":\"term_skv\",\"pid\":\(myPID),\"project_dir\":\"/Volumes/remote/project/SpliceKV\"}}".write(
            toFile: (fxRoot as NSString).appendingPathComponent("peers.json"), atomically: true, encoding: .utf8
        )
        try! "\(myPID)\n".write(toFile: (skvDir as NSString).appendingPathComponent("shell.pid"), atomically: true, encoding: .utf8)
        try! "{\"name\":\"SpliceKV\",\"model\":\"gemini-4-hydrogen-high\",\"started\":\"2026-11-23T16:00:00+09:00\"}".write(
            toFile: (skvDir as NSString).appendingPathComponent("config.json"), atomically: true, encoding: .utf8
        )
        try! "{\"round\":191,\"status\":\"SUCCESS\"}\n".write(
            toFile: (skvDir as NSString).appendingPathComponent("rounds.jsonl"), atomically: true, encoding: .utf8
        )

        let jobLogPath = (skvJobs as NSString).appendingPathComponent("b-line-raw.log")
        try! "running codex raw audit\nstep 3 ok\n".write(toFile: jobLogPath, atomically: true, encoding: .utf8)

        let aliveJob: [String: Any] = [
            "tag": "b-line-raw", "status": "running", "pid": myPID, "child_pid": myPID,
            "cmd": ["codex", "exec", "-m", "gpt-6.2-sol"], "cwd": "/Volumes/remote/project/SpliceKV",
            "log": jobLogPath, "started": "2026-11-23T16:10:00+09:00"
        ]
        let deadJob: [String: Any] = [
            "tag": "ghost-job", "status": "running", "pid": 999_999_99,
            "cmd": ["python3", "old.py"], "log": jobLogPath, "started": "2026-11-23T16:05:00+09:00"
        ]
        let daemonJob: [String: Any] = [
            "tag": "inbox-watch", "status": "running", "pid": myPID,
            "cmd": ["python3", "inbox_watch.py"], "started": "2026-11-23T15:00:00+09:00"
        ]
        let swarmJob: [String: Any] = [
            "tag": "c-line-roofline", "status": "running", "pid": myPID,
            "cmd": ["python3", "-I", "/tools/multipool_swarm.py", "run", "--dir", swarmDir],
            "log": jobLogPath, "started": "2026-11-23T16:15:00+09:00"
        ]
        let blockedSwarmJob: [String: Any] = [
            "tag": "a-line-v2", "status": "failed", "pid": 999_999_98, "rc": 1,
            "cmd": ["python3", "-I", "/tools/multipool_swarm.py", "run", "--dir", blockedSwarmDir],
            "log": jobLogPath, "started": "2026-11-23T16:16:00+09:00"
        ]
        let supersededFailJob: [String: Any] = [
            "tag": "b-line-raw-r1", "status": "failed", "pid": 999_999_97, "rc": 1,
            "cmd": ["codex", "exec", "-m", "gpt-6.2-sol"],
            "log": jobLogPath, "started": "2026-11-23T16:07:00+09:00", "ended": "2026-11-23T16:08:00+09:00"
        ]
        for (name, obj) in [("b-line-raw.json", aliveJob), ("b-line-raw-r1.json", supersededFailJob), ("ghost-job.json", deadJob), ("inbox-watch.json", daemonJob), ("c-line-roofline.json", swarmJob), ("a-line-v2.json", blockedSwarmJob)] {
            let d = try! JSONSerialization.data(withJSONObject: obj)
            try! d.write(to: URL(fileURLWithPath: (skvJobs as NSString).appendingPathComponent(name)))
        }
        try! "{\"swarm_id\":\"skv-c-line\",\"status\":\"running\",\"turns_total\":2,\"members\":{\"author\":{\"model\":\"sonnet\",\"provider\":\"claude\"}}}".write(
            toFile: (swarmDir as NSString).appendingPathComponent("state.json"), atomically: true, encoding: .utf8
        )
        try! "{\"goal\":\"C line roofline falsification\"}".write(
            toFile: (swarmDir as NSString).appendingPathComponent("spec.json"), atomically: true, encoding: .utf8
        )
        try! "{\"seq\":1,\"from\":\"coordinator\",\"body\":\"start\"}\n".write(
            toFile: (swarmDir as NSString).appendingPathComponent("board.jsonl"), atomically: true, encoding: .utf8
        )
        try! "{\"swarm_id\":\"skv-blocked\",\"status\":\"BLOCKED_ESCALATE\",\"reason\":\"@author escalated\"}".write(
            toFile: (blockedSwarmDir as NSString).appendingPathComponent("swarm_summary.json"), atomically: true, encoding: .utf8
        )

        let terms = [
            OrcaTerminalInfo(
                handle: "term_skv",
                worktreeId: "wt_skv",
                worktreePath: "/Volumes/remote/project/SpliceKV",
                tabId: "t1",
                leafId: "l1",
                paneKey: "t1:l1",
                title: "agy-rounds",
                preview: "[agy-rounds 11-23 16:18:13] 等待唤醒\n[agy-rounds 11-23 16:20:28] 第 192 轮进行中：21 步 / 4 次调用",
                lastOutputAt: Date().timeIntervalSince1970,
                connected: true,
                agentIdentity: "antigravity"
            )
        ]

        let realNow = Date().timeIntervalSince1970
        let scan = OrcaMonitor.scanAgyRounds(
            rootPath: fxRoot,
            terminals: terms,
            isPIDAlive: { $0 == myPID },
            now: realNow
        )
        precondition(scan.active.count == 3, "expected agyRound + b-line-raw + swarm active")
        precondition(scan.active.contains { $0.source == .agyRound && $0.status == .running && $0.phaseText.contains("第 192 轮进行中") })
        precondition(scan.active.contains { $0.source == .agyJob && $0.title == "b-line-raw" && $0.agentOrModel == "codex · gpt-6.2-sol" })
        precondition(scan.active.contains { $0.source == .swarm && $0.phaseText.contains("2轮") })
        precondition(!scan.active.contains { $0.title == "inbox-watch" || $0.title == "ghost-job" })
        precondition(scan.recent.contains { $0.status == .blocked && $0.title == "a-line-v2" })
        precondition(scan.recent.contains { $0.status == .failed && $0.title == "ghost-job" })
        precondition(!scan.recent.contains { $0.title == "b-line-raw-r1" }, "superseded retried failure must be omitted")
        precondition(OrcaMonitor.jobStem("wave85-rs1-3-dram-r2") == "wave85-rs1-3-dram")
        precondition(OrcaMonitor.jobStem("a-line-v2-builder-codex") == "a-line-v2-builder")
        precondition(OrcaMonitor.compactText("验收 [report.json](file:///a/b) **通过** `rc=0`") == "验收 report.json 通过 rc=0")

        let localAgents = """
        {"ok":true,"result":{"agents":[
          {"orcaSessionId":"s_skv","agent":"antigravity","state":"working","worktreeId":"wt_skv","paneKey":"t1:l1","workspace":"SpliceKV","repo":"SpliceKV","title":"agy 轮次外壳","updatedAt":1795420000000},
          {"orcaSessionId":"s_xixi","agent":"claude","state":"working","worktreeId":"wt_xixi","paneKey":"t2:l2","workspace":"xixi","repo":"Bots","title":"xixi","updatedAt":1795419990000}
        ]}}
        """.data(using: .utf8)
        let wslAgents = """
        {"ok":true,"result":{"agents":[
          {"orcaSessionId":"w_1","agent":"codex","state":"working","worktreeId":"wt_wsl","paneKey":"wt:wl","workspace":"dac","repo":"dac_paper","title":"WSL Codex","updatedAt":1795419980000}
        ]}}
        """.data(using: .utf8)
        let wslProbe = RemoteCollector.parseTasks("""
        {"__tasks__":{"sampled_at":1795420000,"host_vitals":{"mem_total_gb":47.0,"mem_free_gb":38.5,"root_disk_free_gb":65.0,"load_1m":4.2},"tasks":[{"id":"agydisp:w1","kind":"agydisp","agent":"claude","model":"claude-opus-5-5","effort":"high","project":"dse-harness/eval-int","title":"claude · eval-int","cwd":"/home/xixilys/orca/workspaces/dse-harness/eval-int","status":"running","started_at":1795419700,"last_output_at":1795419700,"pid":66113,"rss_mb":410.0,"out_bytes":0,"child_step":"pytest tests/unit (1m20s)","log_tail":"running","command":"claude -p"}],"recent_tasks":[],"sched":{"present":true,"hub_alive":true,"state_age_s":5,"budget_text":"¥0.0/50 peak","active_runs":[{"id":"sched:r1","kind":"sched","agent":"codex","model":"gpt-6.2-sol","effort":"medium","project":"dse-be","title":"BE · node1","status":"running","started_at":1795419900,"last_output_at":1795419900,"out_bytes":0,"child_step":"dev"}],"recent_runs":[],"open_asks":[{"id":"ask-live","project":"dse-be","line":"BE","category":"goal_change","question":"Approve?"}],"warnings":[]}}}
        {"__ok__":true,"count":1}
        """, host: "wsl", latencyMs: 380)!

        let merged = OrcaMonitor.mergeSnapshot(
            localAgentsJSON: localAgents,
            localWorktreesJSON: nil,
            localInboxJSON: nil,
            localTerminals: terms,
            localWorkersJSON: nil,
            macLatencyMs: 120,
            macUpdatedAt: realNow,
            agyScan: scan,
            wslOrcaAgentsJSON: wslAgents,
            wslOrcaWorktreesJSON: nil,
            wslOrcaInboxJSON: nil,
            wslOrcaWorkersJSON: nil,
            wslOrcaLatencyMs: 410,
            wslOrcaUpdatedAt: realNow,
            wslOrcaError: nil,
            hasWSLEnvironment: true,
            remoteProbes: ["wsl": wslProbe],
            remoteErrors: [:],
            remoteUpdatedAt: ["wsl": realNow],
            dismissed: [:],
            now: realNow
        )
        precondition(merged.macActiveCount == 4, "3 from agyScan + xixi Claude (deduped SpliceKV paneKey)")
        precondition(merged.wslActiveCount == 3, "WSL Orca + agydisp + sched active_run")
        precondition(merged.activeTaskCount == 7)
        precondition(merged.blockedTaskCount == 0 && merged.recentFailedCount >= 2, "recent failures must not inflate live blockedTaskCount")
        precondition(merged.pending.contains { $0.id == "sched-ask:ask-live" })
        precondition(merged.collectors.count == 4 && merged.collectors.allSatisfy(\.reachable))
        precondition(merged.wslSummary?.schedHubAlive == true && merged.wslSummary?.memFreeGB == 38.5)

        let silentTask = MonitoredTask(
            id: "t-silent", host: .wsl, hostLabel: "WSL", source: .wslAgent, status: .running,
            project: "p", title: "t", agentOrModel: "claude", phaseText: "等待首段输出", logTail: "",
            startedAt: nowTS - 250, lastActivityAt: nowTS - 250, pid: 1, rssMB: nil, cwd: nil,
            logPath: nil, terminalHandle: nil, worktreeId: nil, paneKey: nil, environment: nil, commandPreview: nil
        )
        let activeChildTask = MonitoredTask(
            id: "t-child", host: .wsl, hostLabel: "WSL", source: .wslAgent, status: .running,
            project: "p", title: "t", agentOrModel: "claude", phaseText: "子进程: pytest (4m)", logTail: "",
            startedAt: nowTS - 250, lastActivityAt: nowTS - 250, pid: 2, rssMB: nil, cwd: nil,
            logPath: nil, terminalHandle: nil, worktreeId: nil, paneKey: nil, environment: nil, commandPreview: nil
        )
        precondition(silentTask.isStaleSilent(at: nowTS))
        precondition(!activeChildTask.isStaleSilent(at: nowTS))

        // Historical settled workers with `liveness: unverifiable` must not flood active tasks.
        let localWorkersJSON = """
        {"ok":true,"result":{"workers":[
          {"dispatchId":"w_old_ok","taskId":"t_old_ok","state":"succeeded","liveness":"unverifiable","attention":["unverifiable"],"workspace":"repo::/tmp/wahoo"},
          {"dispatchId":"w_old_fail","taskId":"t_old_fail","state":"failed","liveness":"unverifiable","terminalState":"retained","workspace":"repo::/tmp/huchen"},
          {"dispatchId":"w_live","taskId":"t_live","state":"ready","outcome":"in_progress","liveness":"live","agent":"codex/gpt-6.2-astra","terminal":"term_skv","workspace":"repo::/tmp/be-method-audit"}
        ]}}
        """.data(using: .utf8)
        let termMap = Dictionary(terms.map { ($0.handle, $0) }, uniquingKeysWith: { a, _ in a })
        let parsed = OrcaMonitor.parseWorkers(localWorkersJSON, host: .mac, hostLabel: "Mac", environment: nil, terminalsByHandle: termMap, now: nowTS)
        precondition(parsed.active.count == 1 && parsed.active[0].status == .running && parsed.active[0].agentOrModel == "codex/gpt-6.2-astra" && parsed.recent.isEmpty)
        precondition(!parsed.active[0].logTail.isEmpty && !parsed.active[0].phaseText.contains("unverifiable"))
    }

    // 3) NotchQuotaSummary aggregation & strict vm2api Codex exclusion
    do {
        let tNow: TimeInterval = 1_800_000_000
        let vm1 = VM2APIQuota.Account(
            vmID: "vm-01", host: "jp-elaina", provider: .claude,
            fiveHour: QuotaWindow(usedPct: 20, resetsAt: tNow + 3600, capturedAt: tNow, windowSeconds: 18000),
            sevenDay: QuotaWindow(usedPct: 30, resetsAt: tNow + 86400, capturedAt: tNow, windowSeconds: 604800)
        )
        let vmCodex = VM2APIQuota.Account(
            vmID: "vm-03", host: "jp-elaina", provider: .codex,
            fiveHour: QuotaWindow(usedPct: 10, resetsAt: tNow + 3600, capturedAt: tNow, windowSeconds: 18000),
            sevenDay: QuotaWindow(usedPct: 90, resetsAt: tNow + 86400, capturedAt: tNow, windowSeconds: 604800)
        )
        let acct = AccountIdentity(provider: "openai", accountID: "codex-main")!
        let card = AccountPresentation(
            id: acct.key, account: acct, usage: nil,
            quotas: [AccountQuotaObservation(account: acct, source: "Codex", provider: "openai", pool: "codex", window: "week", resetAt: tNow + 86400, capturedAt: tNow, usedPercent: 50)]
        )
        // Even if monitoredSubsRaw explicitly lists vm2api:codex:jp-elaina:vm-03, vm2api Codex must remain excluded.
        let explicitRaw = "\(acct.key),vm2api:claude:jp-elaina:vm-01,vm2api:codex:jp-elaina:vm-03"
        let summary = NotchQuotaSummary.build(accountCards: [card], plans: [], vmAccounts: [vm1, vmCodex], history: UsageHistory.Snapshot(), monitoredSubsRaw: explicitRaw, now: tNow)
        precondition(summary.pools.count == 2 && summary.overallRemainingPct == 60 && summary.tightestPool?.primaryRemaining == 50)
        let hidden = NotchQuotaSummary.build(accountCards: [card], plans: [], vmAccounts: [vm1, vmCodex], history: UsageHistory.Snapshot(), monitoredSubsRaw: "__none__", now: tNow)
        precondition(hidden.pools.isEmpty && hidden.overallRemainingPct == nil)
    }

    // 4) NotchGeometry menu-bar-safe placement & NotchShape path bounds
    do {
        let mbp = NotchGeometry.compute(
            screenFrame: NSRect(x: 0, y: 0, width: 1512, height: 982),
            safeAreaTop: 38,
            auxLeft: NSRect(x: 0, y: 944, width: 656, height: 38),
            auxRight: NSRect(x: 856, y: 944, width: 656, height: 38),
            isExpanded: false
        )
        precondition(mbp.hasHardwareNotch && mbp.notchWidth == 200 && mbp.topClearance == 38)
        precondition(mbp.frame.maxY == 982 && mbp.frame.width == 200 + 2 * mbp.leftWingWidth)

        let extFloating = NotchGeometry.compute(
            screenFrame: NSRect(x: 0, y: 0, width: 2048, height: 1152),
            visibleMaxY: 1121,
            safeAreaTop: 0,
            auxLeft: nil,
            auxRight: nil,
            style: .floatingIsland,
            horizontalOffset: 3000,
            verticalGap: 4,
            expandedSize: NSSize(width: 580, height: 316),
            isExpanded: true
        )
        precondition(!extFloating.hasHardwareNotch && extFloating.topClearance == 0)
        precondition(extFloating.frame.maxY == 1117 && extFloating.frame.width == 580 && extFloating.frame.height == 316)
        precondition(extFloating.frame.maxX <= 2048 - 12)

        let shapePath = NotchShape(topCornerRadius: 10, bottomCornerRadius: 18).path(in: CGRect(x: 0, y: 0, width: 240, height: 32))
        precondition(!shapePath.isEmpty && shapePath.boundingRect.width <= 240.01 && shapePath.boundingRect.height <= 32.01)

        // Mirrored status item rect preserves right-edge offset and top menu-bar alignment across displays
        let anchorScreen = NSRect(x: 0, y: 0, width: 2048, height: 1152)
        let anchorStatus = NSRect(x: 1620, y: 1122, width: 180, height: 24)
        let secondScreen = NSRect(x: 2048, y: 262, width: 2048, height: 1152)
        let mirrored = NotchGeometry.mirroredStatusItemRect(
            on: secondScreen,
            visibleMaxY: nil,
            anchorScreenFrame: anchorScreen,
            statusItemFrame: anchorStatus
        )
        precondition(abs((secondScreen.maxX - mirrored.maxX) - (anchorScreen.maxX - anchorStatus.maxX)) < 1.1)
        precondition(mirrored.maxY == secondScreen.maxY && mirrored.height == 30 && mirrored.width == 180)

        // Menu-bar dropdown placement aligns cleanly below menu bar and clamps within right edge
        let nearRightAnchor = NSRect(x: 1800, y: 1121, width: 180, height: 31)
        let dropdown = NotchGeometry.computeMenuBarDropdown(
            screenFrame: anchorScreen,
            visibleMaxY: 1121,
            anchorRect: nearRightAnchor,
            verticalGap: 4,
            expandedSize: NSSize(width: 580, height: 316)
        )
        precondition(!dropdown.hasHardwareNotch && !dropdown.usesConcaveNotch && dropdown.topClearance == 0)
        precondition(dropdown.frame.maxY == 1117 && dropdown.frame.width == 580 && dropdown.frame.height == 316)
        precondition(dropdown.frame.maxX <= anchorScreen.maxX - 12)

        let expandedDropdown = NotchGeometry.computeMenuBarDropdown(
            screenFrame: anchorScreen,
            visibleMaxY: 1121,
            anchorRect: nearRightAnchor,
            verticalGap: 4,
            expandedSize: NSSize(width: 680, height: 400)
        )
        precondition(expandedDropdown.frame.width == 680 && expandedDropdown.frame.height == 400 && expandedDropdown.frame.maxX <= anchorScreen.maxX - 12)

        precondition(NotchGeometry.shouldHideStandaloneDogIcon(enabled: true, style: .menuBar, mergeMenuBarIcon: true))
        precondition(!NotchGeometry.shouldHideStandaloneDogIcon(enabled: false, style: .menuBar, mergeMenuBarIcon: true))
        precondition(!NotchGeometry.shouldHideStandaloneDogIcon(enabled: true, style: .floatingIsland, mergeMenuBarIcon: true))
        precondition(!NotchGeometry.shouldHideStandaloneDogIcon(enabled: true, style: .menuBar, mergeMenuBarIcon: false))

        precondition(!NotchGeometry.isMenuBarWindowPlaced(NSRect(x: 8, y: -11, width: 160, height: 22), on: anchorScreen))
        precondition(NotchGeometry.isMenuBarWindowPlaced(NSRect(x: 3043, y: 1388, width: 160, height: 22), on: secondScreen))

        // CGWindow coordinate mapping checks across primary, side, and top screens
        let cgPrimary = NotchGeometry.cgScreenRect(for: NSRect(x: 0, y: 0, width: 2048, height: 1152), primaryHeight: 1152)
        precondition(cgPrimary == CGRect(x: 0, y: 0, width: 2048, height: 1152))
        let cgSide = NotchGeometry.cgScreenRect(for: NSRect(x: 2048, y: 262, width: 2048, height: 1152), primaryHeight: 1152)
        precondition(cgSide == CGRect(x: 2048, y: -262, width: 2048, height: 1152))
        let cgTop = NotchGeometry.cgScreenRect(for: NSRect(x: -224, y: 1152, width: 2272, height: 1278), primaryHeight: 1152)
        precondition(cgTop == CGRect(x: -224, y: -1278, width: 2272, height: 1278))

        // Hotkey defaults, formatting, and validation checks
        precondition(NotchHotkey.defaultSwitch.label == "⇧⌘S")
        precondition(NotchHotkey.carbonModifiers(from: [.shift, .option]) == UInt32(shiftKey | optionKey))
        precondition(NotchHotkey.displayString(keyCode: UInt32(kVK_ANSI_S), modifiers: UInt32(shiftKey | cmdKey)) == "⇧⌘S")
        precondition(NotchHotkey.displayString(keyCode: UInt32(kVK_ANSI_S), modifiers: UInt32(shiftKey | optionKey)) == "⇧⌥S")
        precondition(NotchHotkey.isValidCustom(keyCode: UInt32(kVK_ANSI_S), modifiers: UInt32(shiftKey | optionKey)))
        precondition(NotchHotkey.isValidCustom(keyCode: UInt32(kVK_ANSI_S), modifiers: UInt32(shiftKey | cmdKey)))
        precondition(NotchHotkey.isValidCustom(keyCode: UInt32(kVK_ANSI_Q), modifiers: UInt32(optionKey)))
        precondition(!NotchHotkey.isValidCustom(keyCode: UInt32(kVK_ANSI_S), modifiers: 0))
        precondition(!NotchHotkey.isValidCustom(keyCode: UInt32(kVK_ANSI_S), modifiers: UInt32(shiftKey)))
    }

    // 5) External project registry, stem-based alert superseding, plain-Chinese format cleanup & unified agent project interface
    let testRegistrySnapshot = ProjectRegistry.Snapshot(
        projects: [
            ProjectRegistry.ProjectDefinition(
                key: "dse-rsi", name: "DSE-RSI",
                aliases: ["dse", "dse_harness", "dse-harness", "dse-rsi", "dse前端"],
                prefixes: ["dse-", "be-w", "fe-w"],
                pathHints: ["dse-tmp", "dse_harness"], anchor: nil
            ),
            ProjectRegistry.ProjectDefinition(
                key: "splicekv", name: "SpliceKV",
                aliases: ["splicekv", "splice", "splic"],
                prefixes: ["skv-"],
                pathHints: ["splicekv", "splice-tmp"], anchor: nil
            ),
            ProjectRegistry.ProjectDefinition(
                key: "diagrtl", name: "DiagRTL",
                aliases: ["diagrtl", "diag"],
                prefixes: ["diagrtl-"],
                pathHints: ["diagrtl"], anchor: nil
            ),
            ProjectRegistry.ProjectDefinition(
                key: "vibedeck", name: "VibeDeck",
                aliases: ["vibedeck", "vibe"],
                prefixes: ["vibedeck-"],
                pathHints: ["vibedeck"], anchor: nil
            ),
        ],
        ignoredBots: Set(["Orca 机器人", "常驻助手", "xixi", "小雪"].map(ProjectRegistry.compactToken))
    )
    ProjectRegistry.shared.withTemporaryRegistry(testRegistrySnapshot) {
        precondition(OrcaMonitor.canonicalProjectKey("科研｜DSE RSI", repo: nil) == "dse-rsi")
        precondition(OrcaMonitor.canonicalProjectName("科研｜DSE RSI", repo: "dse_harness") == "DSE-RSI")
        precondition(OrcaMonitor.canonicalProjectName("DSE-RSI") == "DSE-RSI")
        precondition(OrcaMonitor.canonicalProjectName("开发｜DSE 前端", repo: "dse_harness") == "DSE-RSI")
        precondition(OrcaMonitor.canonicalProjectName("SpliceKV") == "SpliceKV")
        precondition(OrcaMonitor.canonicalProjectName("DiagRTL") == "DiagRTL")

        let nowTS: TimeInterval = 1_800_000_000
        let rawAlerts: [String: Any] = [
            "version": 1, "updated_at": nowTS,
            "items": [
                ["id": "a1", "dedup_key": "skv-sol-pregpu-audit", "source": "agy", "source_label": "AGY", "priority": "urgent", "kind": "blocked", "project": "SpliceKV", "badge": "Splic·卡住", "title": "R1 需关注", "body": "VERDICT: NEEDS_FIX old", "created_at": nowTS - 500],
                ["id": "a2", "dedup_key": "skv-sol-pregpu-audit-r2", "source": "agy", "source_label": "AGY", "priority": "urgent", "kind": "blocked", "project": "SpliceKV", "badge": "Splic·卡住", "title": "R2 需关注", "body": "VERDICT: NEEDS_FIX r2", "created_at": nowTS - 300],
                ["id": "a7", "dedup_key": "skv-sol-pregpu-audit-r7", "source": "agy", "source_label": "AGY", "priority": "urgent", "kind": "blocked", "project": "SpliceKV", "badge": "Splic·卡住", "title": "R7 需关注", "body": "VERDICT: NEEDS_FIX r7", "created_at": nowTS - 100],
                ["id": "h2", "dedup_key": "skv-sol-hwceil-audit-r2", "source": "agy", "source_label": "AGY", "priority": "urgent", "kind": "blocked", "project": "SpliceKV", "badge": "Splic·卡住", "title": "硬件上限 R2", "body": "old", "created_at": nowTS - 400],
                ["id": "h3", "dedup_key": "skv-sol-hwceil-audit-r3", "source": "agy", "source_label": "AGY", "priority": "normal", "kind": "done", "project": "SpliceKV", "badge": "Splic·完成", "title": "硬件上限 R3 已完成", "body": "VERDICT: PASS", "created_at": nowTS - 200],
            ]
        ]
        let alertData = try! JSONSerialization.data(withJSONObject: rawAlerts)
        let deduped = OrcaMonitor.parseBotAlerts(alertsData: alertData, ackData: nil, now: nowTS)
        precondition(deduped.count == 2, "superseded rounds collapse to newest r7 and done h3")
        precondition(deduped.contains { $0.id == "bot:a7" } && !deduped.contains { $0.id == "bot:a1" || $0.id == "bot:a2" || $0.id == "bot:h2" })

        precondition(NotchPlainText.elapsedChinese(30) == "刚刚")
        precondition(NotchPlainText.elapsedChinese(5 * 60) == "5 分钟")
        precondition(NotchPlainText.elapsedChinese(72 * 60) == "1 小时 12 分")
        precondition(NotchPlainText.elapsedChinese(25 * 3600) == "1 天 1 小时")

        let sanitized = NotchPlainText.sanitize("VERDICT: NEEDS_FIX 7002f279 /Volumes/remote/project/.agy_ops/runs/a.md 1.5B 7.0× 6/8")
        precondition(!sanitized.contains("NEEDS_FIX") && !sanitized.contains("7002f279") && !sanitized.contains("/Volumes/"))
        precondition(sanitized.contains("1.5B") && sanitized.contains("7.0×") && sanitized.contains("6/8"))

        let poolEmpty = NotchPoolQuota(id: "plan:Antigravity:3p", shortName: "Agy·3P", fullName: "Antigravity 3P", remaining7d: 0, remaining5h: 0, resetText: "2d", tint: .red, capturedAt: nowTS - 120)
        let quota = NotchQuotaSummary(overallRemainingPct: 50, tightestPool: poolEmpty, pools: [poolEmpty], deviceRows: [], todayTokensText: "100", todayCostText: "")
        var nerf = NerfReport(); nerf.status = .watch; nerf.headline = "模型波动"; nerf.capturedAt = nowTS - 60
        let logins = [
            AccountPresence(deviceID: "local", tool: "Claude", state: .unknown, account: nil, sampledAt: nowTS - 50, basis: .statusUnavailable, method: nil),
            AccountPresence(deviceID: "wsl", tool: "Codex", state: .loggedIn, account: nil, sampledAt: nowTS - 40, basis: .identityUnavailable, method: "chatgpt"),
        ]
        let mbJSON = """
        {"generated_at":1800000000,"board":[{"key":"diagrtl","name":"DiagRTL","status_kind":"owner","worktree_count":1,"lane_count":0,"active_agents":0,"model_mix":[],"counts":{},"lanes":[],"shell":{"name":"DiagRTL","status_kind":"owner","board":{"owner":"本周指标二选一","status":"等主人","status_kind":"owner","progress_at":1799999000}}}]}
        """.data(using: .utf8)!
        let mbRoot = try! MainlineMonitor.decodeRoot(mbJSON)
        var snap = OrcaSnapshot(); snap.reachable = true
        let blockerTask = MonitoredTask(
            id: "t-blk", host: .mac, hostLabel: "Mac", source: .agyJob, status: .blocked,
            project: "SpliceKV", title: "SpliceKV 卡住", agentOrModel: "agy", phaseText: "锁死", logTail: "",
            startedAt: nowTS - 4000, lastActivityAt: nowTS - 4000, pid: nil, rssMB: nil, cwd: nil,
            logPath: nil, terminalHandle: nil, worktreeId: nil, paneKey: nil, environment: nil, commandPreview: nil
        )
        snap.tasks = [blockerTask]
        let issues = NotchIssue.collect(orca: snap, quota: quota, mainline: mbRoot, health: nerf, unconfirmedLogins: logins, now: nowTS)
        precondition(issues.contains { $0.severity == .critical && $0.pillHeadline == "Antigravity 三方周额度用完" })
        precondition(issues.contains { $0.severity == .critical && $0.action == .openMainlineProject("diagrtl") })
        precondition(issues.contains { $0.severity == .warning && $0.action == .openDashboardDetail(DashboardView.healthPage) })
        let ownerIdx = issues.firstIndex { $0.action == .openMainlineProject("diagrtl") }!
        let blockerIdx = issues.firstIndex { $0.id == "task:t-blk" }!
        let quotaIdx = issues.firstIndex { $0.pillHeadline == "Antigravity 三方周额度用完" }!
        precondition(ownerIdx < blockerIdx && blockerIdx < quotaIdx, "owner decision -> project blocker -> exhausted quota even when quota capturedAt is newer")
        let loginIssues = issues.filter { $0.action == .openDashboardDetail(DashboardView.accountsPage) }
        precondition(loginIssues.count == 1 && loginIssues[0].pillHeadline == "2 个账号登录待确认")
        precondition(issues.first?.severity == .critical)

        let capIssue = NotchHUDController.capsuleSummary(issues: issues, orca: snap, quota: quota, config: NotchConfig.shared)
        precondition(capIssue.isIssue && !capIssue.primaryText.contains("Splic") && (capIssue.secondaryText?.contains("另有") ?? false))
        let capOK = NotchHUDController.capsuleSummary(issues: [], orca: snap, quota: quota, config: NotchConfig.shared)
        precondition(!capOK.isIssue && capOK.primaryText == "正常" && (capOK.secondaryText?.contains("额度余") ?? false))

        // 5b) Owner hold.json pause filtering, acknowledged capsule consistency, plain-Chinese sanitizer, bot filtering & WSL hint mapping
        let holdJSON = """
        {
          "DiagRTL": "2026-11-24 主人决定暂停推进（R4 结果看着奇怪），只汇报不续接不派活",
          "DSE": "2026-11-24 21:40 主人给 DSE 开了 Carbon 会话负责完整调度；巡检只汇报不续接",
          "SpliceKV": "2026-11-24 21:40 主人给 SpliceKV 开了 Carbon 会话负责完整调度；巡检只汇报不续接"
        }
        """.data(using: .utf8)
        let pausedMap = NotchHoldReader.pausedProjects(from: holdJSON)
        precondition(pausedMap["diagrtl"] != nil && pausedMap["dse-rsi"] == nil && pausedMap["splicekv"] == nil, "only DiagRTL is paused in hold.json")

        let groupedPaused = NotchIssue.collectGrouped(
            orca: snap, quota: quota, mainline: mbRoot, health: nerf, unconfirmedLogins: logins,
            pausedProjects: pausedMap, dismissedIDs: ["quota-empty:plan:Antigravity:3p:7d"], now: nowTS
        )
        precondition(!groupedPaused.active.contains { $0.projectOrSource == "DiagRTL" }, "paused DiagRTL must not rank in active issues")
        precondition(groupedPaused.paused.contains { $0.projectOrSource == "DiagRTL" }, "paused DiagRTL goes to paused list")
        precondition(groupedPaused.acknowledged.contains { $0.id == "quota-empty:plan:Antigravity:3p:7d" }, "dismissed issue moves to acknowledged list")

        let capAck = NotchHUDController.capsuleSummary(
            issues: [], acknowledgedCount: groupedPaused.acknowledged.count, hasInitialScan: true, orca: snap, quota: quota, config: NotchConfig.shared
        )
        precondition(!capAck.isIssue && capAck.primaryText == "正常（1 条已知晓）")
        let capChecking = NotchHUDController.capsuleSummary(
            issues: [], acknowledgedCount: 0, hasInitialScan: false, orca: snap, quota: quota, config: NotchConfig.shared
        )
        precondition(!capChecking.isIssue && capChecking.primaryText == "检测中…")

        let bugAlertData = try! JSONSerialization.data(withJSONObject: [
            "version": 1, "updated_at": nowTS,
            "items": [
                ["id": "bug1", "dedup_key": "skv-lock", "source": "agy", "source_label": "AGY", "priority": "urgent", "kind": "blocked", "project": "SpliceKV", "badge": "Splic·卡住", "title": "信号锁自锁退出码异常", "body": "信号处理函数重入文件锁，程序退出时自己把自己锁死，在修", "created_at": nowTS - 120]
            ]
        ])
        let bugAlerts = OrcaMonitor.parseBotAlerts(alertsData: bugAlertData, ackData: nil, now: nowTS)
        var bugSnap = OrcaSnapshot(); bugSnap.reachable = true; bugSnap.pending = bugAlerts
        let bugGrouped = NotchIssue.collectGrouped(orca: bugSnap, quota: NotchQuotaSummary(), mainline: nil, health: NerfReport(), unconfirmedLogins: [], now: nowTS)
        precondition(bugGrouped.active.count == 1 && bugGrouped.active[0].severity == .warning, "internal tool lock bug downgrades to warning")

        let dirtyText = "唯一调度子代理（flash Hydrogen）：统筹盯跑 skv-struct-r1-colab-run（arm3..6 + deletion_consistency --fp32 + wave2-r4-dag-v2 + t1 done/PASS + r1_author + 6f5f025）"
        let cleanOwner = NotchPlainText.plainOwnerText(dirtyText, maxLen: 200)
        for forbidden in ["flash", "Hydrogen", "arm3", "deletion_consistency", "--fp32", "wave2", "PASS", "r1_author", "6f5f025", "skv-struct"] {
            precondition(!cleanOwner.contains(forbidden), "forbidden token leaked: \(forbidden) in \(cleanOwner)")
        }

        precondition(NotchPlainText.countdownChinese(to: nowTS + (2 * 86400 + 4 * 3600), now: nowTS) == "2 天 4 小时")
        precondition(NotchPlainText.countdownChinese(to: nowTS + 3300, now: nowTS) == "55 分钟")
        precondition(NotchPlainText.countdownChinese(to: nowTS + 30, now: nowTS) == "不足 1 分钟")
        precondition(NotchPlainText.countdownChinese(to: nowTS - 5, now: nowTS) == "已重置")

        precondition(OrcaMonitor.isResidentBotProject("Orca 机器人") && OrcaMonitor.isResidentBotProject("常驻助手") && !OrcaMonitor.isResidentBotProject("DSE-RSI"))
        precondition(OrcaMonitor.canonicalProjectName("xixilys", repo: nil, hint: "gem5.fast --outdir=/mnt/wsl/wsl-scratch/dse-tmp/ablation") == "DSE-RSI")

        // 5c) Authoritative msg_80380945cf1a capsule/tab routing, 48h decision expiry, and 1:1 count reconciliation
        precondition(NotchHUDController.defaultTab(decisionsCount: 2, problemsCount: 1) == .decisions)
        precondition(NotchHUDController.defaultTab(decisionsCount: 0, problemsCount: 1) == .issues)
        precondition(NotchHUDController.defaultTab(decisionsCount: 0, problemsCount: 0) == .projects)

        let mQuotaEmpty = NotchHUDController.capsuleModel(
            decisions: [], problems: groupedPaused.problems, runningCount: 5, acknowledgedCount: 0, hasInitialScan: true, orca: snap
        )
        precondition(mQuotaEmpty.dot == .orange || mQuotaEmpty.dot == .red)

        let quotaOnlyProblem = NotchIssue(
            id: "quota-empty:plan:Antigravity:3p:7d:2d",
            severity: .critical, priorityRank: 2, isDecision: false,
            categoryLabel: "额度用完", projectOrSource: "Antigravity 三方",
            pillHeadline: "Antigravity 三方周额度用完", title: "Antigravity 三方周额度已用完（剩余 0%）",
            detail: "", sinceAt: nowTS - 60, timeNote: nil,
            actionLabel: "查看额度", action: .openTab(.quotas)
        )
        let warnOnlyProblem = NotchIssue(
            id: "health:watch:1", severity: .warning, priorityRank: 4, isDecision: false,
            categoryLabel: "模型提醒", projectOrSource: "模型检查",
            pillHeadline: "模型检查有提醒", title: "模型检查有提醒",
            detail: "", sinceAt: nowTS - 60, timeNote: nil,
            actionLabel: "查看", action: .openTab(.tools)
        )
        let sampleDecision1 = NotchIssue(
            id: "dec-1", severity: .critical, priorityRank: 0, isDecision: true,
            categoryLabel: "需拍板", projectOrSource: "DSE-RSI",
            pillHeadline: "DSE-RSI 等你拍板", title: "是否切换基线", detail: "",
            sinceAt: nowTS - 100, timeNote: nil, actionLabel: "去讨论", action: .openTab(.decisions)
        )
        let sampleDecision2 = NotchIssue(
            id: "dec-2", severity: .critical, priorityRank: 0, isDecision: true,
            categoryLabel: "需拍板", projectOrSource: "SpliceKV",
            pillHeadline: "SpliceKV 等你拍板", title: "确认上卡方案", detail: "",
            sinceAt: nowTS - 200, timeNote: nil, actionLabel: "去讨论", action: .openTab(.decisions)
        )

        let mCritOnly = NotchHUDController.capsuleModel(
            decisions: [], problems: [quotaOnlyProblem], runningCount: 5, hasInitialScan: true, orca: snap
        )
        precondition(mCritOnly.dot == .red && mCritOnly.decisionCount == 0 && mCritOnly.criticalPhrase == "三方额度用完" && (mCritOnly.criticalPhrase?.count ?? 99) <= 10)
        let layoutCrit = NotchHUDController.capsuleLayout(model: mCritOnly)
        precondition(NotchHUDController.tabForCapsuleClick(x: layoutCrit.runningRange.lowerBound + 2, layout: layoutCrit, model: mCritOnly, problemsCount: 1) == .projects)
        precondition(NotchHUDController.tabForCapsuleClick(x: layoutCrit.decisionRange.lowerBound + 2, layout: layoutCrit, model: mCritOnly, problemsCount: 1) == .decisions)
        precondition(NotchHUDController.tabForCapsuleClick(x: 4, layout: layoutCrit, model: mCritOnly, problemsCount: 1) == .issues)

        let mWarnOnly = NotchHUDController.capsuleModel(
            decisions: [], problems: [warnOnlyProblem], runningCount: 3, hasInitialScan: true, orca: snap
        )
        precondition(mWarnOnly.dot == .orange && mWarnOnly.criticalPhrase == nil)

        let mGreen = NotchHUDController.capsuleModel(
            decisions: [], problems: [], runningCount: 2, hasInitialScan: true, orca: snap
        )
        precondition(mGreen.dot == .green && mGreen.criticalPhrase == nil)

        let mTwoDec = NotchHUDController.capsuleModel(
            decisions: [sampleDecision1, sampleDecision2], problems: [], runningCount: 4, hasInitialScan: true, orca: snap
        )
        precondition(mTwoDec.dot == .red && mTwoDec.decisionCount == 2 && mTwoDec.criticalPhrase != nil && (mTwoDec.criticalPhrase?.count ?? 99) <= 10)
        let layoutDec = NotchHUDController.capsuleLayout(model: mTwoDec)
        precondition(NotchHUDController.tabForCapsuleClick(x: 4, layout: layoutDec, model: mTwoDec, problemsCount: 0) == .decisions)

        // 48h decision expiry check
        let expiredMBJSON = """
        {"generated_at":1800000000,"board":[{"key":"dseharness","name":"DSE-RSI","status_kind":"owner","worktree_count":1,"lane_count":0,"active_agents":0,"model_mix":[],"counts":{},"lanes":[],"shell":{"name":"DSE-RSI","status_kind":"owner","board":{"owner":"49小时前的旧待办","status":"等主人","status_kind":"owner","progress_at":1799823600}}}]}
        """.data(using: .utf8)!
        let expiredMB = try! MainlineMonitor.decodeRoot(expiredMBJSON)
        let expGroup = NotchIssue.collectGrouped(orca: snap, quota: NotchQuotaSummary(), mainline: expiredMB, health: NerfReport(), unconfirmedLogins: [], now: nowTS)
        precondition(expGroup.decisions.isEmpty && expGroup.expired.count == 1, ">48h stale owner decision must expire out of active decisions")

        // Stale working wrapper in agentListJSON vs mainAgent done in worktreePSJSON
        let staleWrapAgents = """
        {"ok":true,"result":{"agents":[
          {"orcaSessionId":"s_stale","agent":"antigravity","state":"working","worktreeId":"wt_dse","paneKey":"tab1:pane_stale","workspace":"科研｜DSE RSI","repo":"dse_harness","title":"old","updatedAt":1795400000000},
          {"orcaSessionId":"s_live","agent":"antigravity","state":"working","worktreeId":"wt_dse","paneKey":"tab1:pane_live","workspace":"科研｜DSE RSI","repo":"dse_harness","title":"active","updatedAt":1795400010000}
        ]}}
        """.data(using: .utf8)
        let staleWrapWT = """
        {"ok":true,"result":{"worktrees":[
          {"worktreeId":"wt_dse","displayName":"科研｜DSE RSI","repo":"dse_harness","isArchived":false,"unread":false,"agents":[
            {"paneKey":"tab1:pane_stale","orcaSessionId":"s_stale","state":"working","mainAgent":{"state":"done"},"children":[],"activity":{"status":"unverifiable"}},
            {"paneKey":"tab1:pane_live","orcaSessionId":"s_live","state":"working","mainAgent":null,"children":[],"activity":{"status":"working"}}
          ]}
        ]}}
        """.data(using: .utf8)
        let staleWrapParsed = OrcaMonitor.parseSnapshot(agentListJSON: staleWrapAgents, worktreePSJSON: staleWrapWT, inboxJSON: nil, dismissed: [:], now: nowTS)
        precondition(staleWrapParsed.running.count == 1 && staleWrapParsed.running[0].id == "s_live", "done mainAgent wrapper must not count as running")

        // withBotAlertsAndStatuses deduplication against matching agyJob + liveRunningTasks filtering resident bots
        var baseDedupSnap = OrcaSnapshot(); baseDedupSnap.reachable = true
        baseDedupSnap.tasks = [
            MonitoredTask(
                id: "agy-job:SpliceKV:skv-struct-r1-colab-run", host: .mac, hostLabel: "Mac", source: .agyJob, status: .running,
                project: "SpliceKV", title: "skv-struct-r1-colab-run", agentOrModel: "python", phaseText: "running",
                logTail: "", startedAt: nowTS - 100, lastActivityAt: nowTS - 50, pid: 1234, rssMB: nil,
                cwd: nil, logPath: nil, terminalHandle: nil, worktreeId: nil, paneKey: nil, environment: nil, commandPreview: nil
            ),
            MonitoredTask(
                id: "orca-mac:bot1", host: .mac, hostLabel: "Mac", source: .orcaAgent, status: .running,
                project: "小雪｜常驻助手", title: "xixi", agentOrModel: "claude", phaseText: "chat",
                logTail: "", startedAt: nowTS - 10, lastActivityAt: nowTS - 10, pid: nil, rssMB: nil,
                cwd: nil, logPath: nil, terminalHandle: nil, worktreeId: nil, paneKey: nil, environment: nil, commandPreview: nil
            )
        ]
        let reportStatus = AgentStatusItem(
            id: "splicekv:skv-struct-r1-colab-run", project: "SpliceKV", lane: "skv-struct-r1-colab-run",
            state: .running, summary: "首轮门禁全绿通过", progress: "", source: "Colab", model: "", host: .mac,
            pid: nil, filePath: nil, cwd: nil, terminalHandle: nil, paneKey: nil, worktreeId: nil, environment: nil,
            updatedAt: nowTS - 5, expiresAt: nowTS + 300
        )
        let mergedReportSnap = OrcaMonitor.withBotAlertsAndStatuses(baseDedupSnap, alerts: [], statuses: [reportStatus], now: nowTS)
        precondition(mergedReportSnap.tasks.count == 2 && mergedReportSnap.tasks[0].phaseText.contains("首轮门禁全绿通过"), "matching status must enrich existing job instead of duplicating")
        let filteredLive = NotchHUDController.liveRunningTasks(from: mergedReportSnap)
        precondition(filteredLive.count == 1 && filteredLive[0].project == "SpliceKV", "liveRunningTasks excludes resident bots")

        // 5d) Generic format cleanup, friendly subprocess labels, zero-config multi-project registry, AgentProjectSummary, 1:1 count
        let dirtyGeneric = "[报告](file:///tmp/a.md) VERDICT: NEEDS_FIX 7002f279 --fp32 rc=1 wave2-r4-dag-v2 `run_all.py` 已收敛到 1100+/1600 步；最新结果：带宽 7.0×。"
        let cleanGeneric = NotchPlainText.plainProjectSummary(now: dirtyGeneric, result: nil, fallback: "", maxLen: 120)
        for badTok in ["file://", "VERDICT", "NEEDS_FIX", "7002f279", "--fp32", "rc=1", "wave2", "run_all.py", "`"] {
            precondition(!cleanGeneric.contains(badTok), "generic sanitizer leaked '\(badTok)': \(cleanGeneric)")
        }
        precondition(cleanGeneric.contains("1100+/1600") && cleanGeneric.contains("7.0×"), "generic sanitizer must preserve numeric metrics: \(cleanGeneric)")

        // Generic WSL subprocess categorization (no raw Python flags / sys.argv fragments / double parens)
        precondition(OrcaMonitor.friendlySubprocessPhase("python3 -c import cProfile,pstats,sys sys.argv=['x'] (1m09s)") == "正在运行后台脚本 (1m09s)")
        precondition(OrcaMonitor.friendlySubprocessPhase("pytest tests/unit (42s)") == "正在运行自动化测试 (42s)")
        precondition(OrcaMonitor.friendlySubprocessPhase("verilator --cc top.v (12s)") == "正在编译构建 (12s)")
        precondition(OrcaMonitor.friendlySubprocessPhase("tool ( (35s)") == "后台任务运行中 (35s)")

        // Zero-config project resolution with EMPTY registry + .vibedeck.json discovery
        ProjectRegistry.shared.withTemporaryRegistry(.empty) {
            precondition(OrcaMonitor.canonicalProjectName("PhotonSim") == "PhotonSim")
            precondition(OrcaMonitor.canonicalProjectKey("PhotonSim") == "photonsim")
            let tmpProjRoot = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("vibe_marker_\(UUID().uuidString)")
            let tmpSub = tmpProjRoot.appendingPathComponent("sub/work")
            try! FileManager.default.createDirectory(at: tmpSub, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: tmpProjRoot) }
            try! Data("{\"name\":\"PhotonSim\"}".utf8).write(to: tmpProjRoot.appendingPathComponent(".vibedeck.json"))
            precondition(OrcaMonitor.canonicalProjectName("xixilys", cwd: tmpSub.path) == "PhotonSim")
        }

        // Unified AgentProjectSummary (hud-projects.json) parsing, PID/TTL checks, remote merge, and priority over fallback
        let projData = """
        {"version":1,"items":[
          {"id":"photonsim","project":"PhotonSim","status":"active","doing":"正在并行对比 3 组光学链路","result":"延迟收敛至 12.4 ns","blocker":"","next":"切入功耗验证","source":"AGY","host":"mac","pid":9999999,"updated_at":\(nowTS - 5),"expires_at":\(nowTS + 600)},
          {"id":"expired","project":"ExpiredProj","status":"active","doing":"expired","updated_at":\(nowTS - 5),"expires_at":\(nowTS - 1)},
          {"id":"photonsim2","project":"PhotonSim","status":"active","doing":"正在并行对比 3 组光学链路","result":"延迟收敛至 12.4 ns","source":"AGY","host":"mac","pid":\(Int(ProcessInfo.processInfo.processIdentifier)),"updated_at":\(nowTS - 3),"expires_at":\(nowTS + 600)}
        ]}
        """.data(using: .utf8)
        let parsedProjs = OrcaMonitor.parseAgentProjects(data: projData, now: nowTS)
        precondition(parsedProjs.count == 1 && parsedProjs[0].project == "PhotonSim" && parsedProjs[0].doing == "正在并行对比 3 组光学链路")

        let remoteWire = """
        {"__tasks__":{"sampled_at":\(nowTS),"host_vitals":{},"tasks":[],"recent_tasks":[],"agent_statuses":[],"agent_projects":[{"id":"qsim","project":"QuantumSim","status":"active","doing":"WSL 量子电路仿真推进中","result":"保真度 99.1%","host":"wsl","pid":424242,"updated_at":\(nowTS - 1),"expires_at":\(nowTS + 600)}],"sched":{"present":false,"hub_alive":false,"active_runs":[],"recent_runs":[],"open_asks":[],"warnings":[]}}}
        {"__ok__":true,"count":0}
        """
        let remoteProbe = RemoteCollector.parseTasks(remoteWire, host: "wsl", latencyMs: 50)!
        let mergedRemoteProj = OrcaMonitor.mergeSnapshot(
            localAgentsJSON: nil, localWorktreesJSON: nil, localInboxJSON: nil,
            localTerminals: [], localWorkersJSON: nil, macLatencyMs: 5, macUpdatedAt: nowTS, agyScan: nil,
            wslOrcaAgentsJSON: nil, wslOrcaWorktreesJSON: nil, wslOrcaInboxJSON: nil, wslOrcaWorkersJSON: nil,
            wslOrcaLatencyMs: nil, wslOrcaUpdatedAt: nil, wslOrcaError: nil, hasWSLEnvironment: false,
            remoteProbes: ["wsl": remoteProbe], remoteErrors: [:], remoteUpdatedAt: ["wsl": nowTS],
            dismissed: [:], now: nowTS
        )
        let withLocalProj = OrcaMonitor.withBotAlertsAndStatuses(mergedRemoteProj, alerts: [], statuses: [], projectSummaries: parsedProjs, now: nowTS)
        precondition(withLocalProj.agentProjects.count == 2, "must merge WSL remote and Mac local project summaries")
        precondition(NotchHUDController.liveRunningTasks(from: withLocalProj).isEmpty, "project summaries must not inflate runningTasks count")
        let cardPreviews = NotchHUDController.projectCardPreviewSummary(
            from: withLocalProj, runningTasks: NotchHUDController.liveRunningTasks(from: withLocalProj)
        )
        precondition(cardPreviews.contains { $0.name == "PhotonSim" && $0.action.contains("延迟收敛至 12.4 ns") && $0.runningCount == 0 })
        precondition(cardPreviews.contains { $0.name == "QuantumSim" && $0.action.contains("保真度 99.1%") && $0.runningCount == 0 })

        // Prompt line starting with `>` or containing conversational markers must never be echoed as phaseText
        precondition(OrcaMonitor.isRawUserQuestion("> token统计没有agy的喵，也没有deepseek的喵"))
        precondition(OrcaMonitor.agentPhaseText(
            lastMessage: nil, toolName: nil, toolInput: nil, workingMode: nil,
            termPreview: "> token统计没有agy的喵，也没有deepseek的喵", termTitle: nil,
            agentTitle: "token统计没有agy的喵", projectName: "DSE-RSI"
        ) == "正在推进当前会话任务")

        // Unpriced Antigravity and WSL DeepSeek (DSH) must still appear in todayTokenShares & deviceRows
        var tokSnap = UsageHistory.Snapshot()
        tokSnap.capturedAt = nowTS
        var totAgy = UsageHistory.Totals(); totAgy.ctx = 90_000_000; totAgy.out = 10_000_000; totAgy.turns = 120
        var totDsh = UsageHistory.Totals(); totDsh.ctx = 6_000_000; totDsh.out = 230_000; totDsh.turns = 62
        tokSnap.todayBySource = ["Antigravity": totAgy, "DSH · wsl": totDsh]
        tokSnap.accountUsage.todayBySource = [
            "Antigravity": AccountUsageTotals(usage: UsageHistory.ModelTotals(ctx: 90_000_000, cacheRead: 0, cacheWrite: 0, out: 10_000_000), requests: 120, equivalentCostByCurrency: [:], unpricedRequests: 120),
            "DSH · wsl": AccountUsageTotals(usage: UsageHistory.ModelTotals(ctx: 6_000_000, cacheRead: 0, cacheWrite: 0, out: 230_000), requests: 62, equivalentCostByCurrency: [:], unpricedRequests: 62),
        ]
        let tokQuotaSummary = NotchQuotaSummary.build(
            accountCards: [], plans: [], vmAccounts: [], history: tokSnap, monitoredSubsRaw: "", now: nowTS
        )
        precondition(tokQuotaSummary.todayTokenShares.contains(where: { $0.tool == "Antigravity" && $0.tokens == 100_000_000 }))
        precondition(tokQuotaSummary.todayTokenShares.contains(where: { $0.tool == "DeepSeek" && $0.tokens == 6_230_000 }))
        precondition(tokQuotaSummary.deviceRows.contains(where: { $0.label.contains("WSL · DeepSeek") }))
        precondition(OrcaMonitor.canonicalProjectName("be-w93-shared-fetch-1123") == "DSE-RSI")
        precondition(NotchPlainText.plainOwnerText("子进程: codex-code-mode-host grpc+stdio:// (5m24s)") == "后台任务运行中")

        let alewifeAgents = """
        {"ok":true,"result":{"agents":[
          {"orcaSessionId":"s_alewife","agent":"antigravity","state":"working","worktreeId":"wt_alewife","paneKey":"tab_ale:pane_ale","workspace":"SpliceKV｜0.5B结构首轮代码","repo":"SpliceKV","title":"0.5B 结构消融主控","updatedAt":1795538300000},
          {"orcaSessionId":"s_dse_q","agent":"antigravity","state":"working","worktreeId":"wt_dse","paneKey":"tab_dse:pane_q","workspace":"科研｜DSE RSI","repo":"dse_harness","title":"为什么我看不到orca bot呀 我在手机上用不了bot那这个bot的意义是什么","updatedAt":1795538350000}
        ]}}
        """.data(using: .utf8)
        let alewifeWT = """
        {"ok":true,"result":{"worktrees":[
          {"worktreeId":"wt_alewife","displayName":"SpliceKV｜0.5B结构首轮代码","repo":"SpliceKV","isArchived":false,"unread":false,"agents":[
            {"paneKey":"tab_ale:pane_ale","orcaSessionId":"s_alewife","state":"working","toolName":"edit_file","mainAgent":{"state":"working"},"children":[],"activity":{"status":"working"}}
          ]},
          {"worktreeId":"wt_dse","displayName":"科研｜DSE RSI","repo":"dse_harness","isArchived":false,"unread":false,"agents":[
            {"paneKey":"tab_dse:pane_q","orcaSessionId":"s_dse_q","state":"working","toolName":"run_command","toolInput":"orca orchestration check","children":[],"activity":{"status":"working"}}
          ]}
        ]}}
        """.data(using: .utf8)
        let alewifeSnap = OrcaMonitor.parseSnapshot(agentListJSON: alewifeAgents, worktreePSJSON: alewifeWT, inboxJSON: nil, dismissed: [:], now: nowTS)
        precondition(alewifeSnap.running.count == 2 && alewifeSnap.running.contains(where: { $0.id == "s_alewife" }), "active alewife Carbon session must count in running")
        let mergedAle = OrcaMonitor.mergeSnapshot(
            localAgentsJSON: alewifeAgents, localWorktreesJSON: alewifeWT, localInboxJSON: nil,
            localTerminals: [], localWorkersJSON: nil, macLatencyMs: 10, macUpdatedAt: nowTS, agyScan: nil,
            wslOrcaAgentsJSON: nil, wslOrcaWorktreesJSON: nil, wslOrcaInboxJSON: nil, wslOrcaWorkersJSON: nil,
            wslOrcaLatencyMs: nil, wslOrcaUpdatedAt: nil, wslOrcaError: nil, hasWSLEnvironment: false,
            remoteProbes: [:], remoteErrors: [:], remoteUpdatedAt: [:], dismissed: [:], now: nowTS
        )
        let aleLive = NotchHUDController.liveRunningTasks(from: mergedAle)
        precondition(aleLive.count == 2 && aleLive.contains(where: { $0.project == "SpliceKV" }))
        let dseLiveTask = aleLive.first(where: { $0.project == "DSE-RSI" })!
        precondition(dseLiveTask.phaseText == "正在执行命令与状态检查", "expected action description, got: \(dseLiveTask.phaseText)")
        let dsePlainTask = NotchPlainText.plainRunningTaskTitle(dseLiveTask)
        precondition(!dsePlainTask.detail.contains("为什么我看不到orca bot呀"), "must not leak raw user question: \(dsePlainTask.detail)")
        precondition(OrcaMonitor.agentPhaseText(lastMessage: nil, toolName: nil, toolInput: nil, workingMode: nil, termPreview: nil, termTitle: nil, agentTitle: "为什么我看不到orca bot呀", projectName: "DSE-RSI") == "正在推进当前会话任务")

        // Tightened height for sparse Issues tab vs expanded views
        let hTestState = NotchHUDState()
        hTestState.activeTab = .issues
        hTestState.problems = [warnOnlyProblem]
        hTestState.acknowledgedIssues = [quotaOnlyProblem]
        let sparseIssuesH = NotchHUDController.expandedHeight(for: hTestState)
        precondition(sparseIssuesH <= 300, "sparse Issues tab height must be tightened, got \(sparseIssuesH)")
        hTestState.activeTab = .quotas
        precondition(NotchHUDController.expandedHeight(for: hTestState) == 440)
        hTestState.activeTab = .projects
        hTestState.showTaskDetails = true
        precondition(NotchHUDController.expandedHeight(for: hTestState) == 440)

        // 1:1 count reconciliation across normal, empty-project, bot, and paused tasks
        var recSnap = OrcaSnapshot(); recSnap.reachable = true
        recSnap.tasks = [
            blockerTask, // blocked -> excluded from liveRunning
            MonitoredTask(id: "r1", host: .mac, hostLabel: "Mac", source: .orcaAgent, status: .running, project: "SpliceKV", title: "a", agentOrModel: "agy", phaseText: "ok", logTail: "", startedAt: nowTS, lastActivityAt: nowTS, pid: nil, rssMB: nil, cwd: nil, logPath: nil, terminalHandle: nil, worktreeId: nil, paneKey: nil, environment: nil, commandPreview: nil),
            MonitoredTask(id: "r2", host: .mac, hostLabel: "Mac", source: .orcaAgent, status: .running, project: "", title: "anon", agentOrModel: "claude", phaseText: "ok", logTail: "", startedAt: nowTS, lastActivityAt: nowTS, pid: nil, rssMB: nil, cwd: nil, logPath: nil, terminalHandle: nil, worktreeId: nil, paneKey: nil, environment: nil, commandPreview: nil),
            MonitoredTask(id: "r3", host: .mac, hostLabel: "Mac", source: .orcaAgent, status: .running, project: "DiagRTL", title: "paused-but-live", agentOrModel: "codex", phaseText: "ok", logTail: "", startedAt: nowTS, lastActivityAt: nowTS, pid: nil, rssMB: nil, cwd: nil, logPath: nil, terminalHandle: nil, worktreeId: nil, paneKey: nil, environment: nil, commandPreview: nil),
            MonitoredTask(id: "r_bot", host: .mac, hostLabel: "Mac", source: .orcaAgent, status: .running, project: "小雪｜常驻助手", title: "bot", agentOrModel: "claude", phaseText: "ok", logTail: "", startedAt: nowTS, lastActivityAt: nowTS, pid: nil, rssMB: nil, cwd: nil, logPath: nil, terminalHandle: nil, worktreeId: nil, paneKey: nil, environment: nil, commandPreview: nil),
        ]
        let recLive = NotchHUDController.liveRunningTasks(from: recSnap)
        precondition(recLive.count == 3 && NotchHUDController.reconciledRunningProjectCount(runningTasks: recLive, pausedProjects: ["diagrtl": "paused"]) == 3)

        // 5e) Msg_308d1ca8ba9a fixes: dead agy-round must not resurrect, PID-less statuses share pane 1:1,
        // live retry job auto-supersedes stale failure alerts of the same stem, and full project names in capsule
        let deadRoot = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("vibe_dead_round_\(UUID().uuidString)")
        let deadProjDir = deadRoot.appendingPathComponent("run/DSE-RSI")
        try! FileManager.default.createDirectory(at: deadProjDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: deadRoot) }
        try! Data("{\"DSE-RSI\":{\"terminal\":\"term_dead\",\"pid\":99999999}}".utf8)
            .write(to: deadRoot.appendingPathComponent("peers.json"))
        try! Data("99999999\n".utf8).write(to: deadProjDir.appendingPathComponent("shell.pid"))
        let staleTerms = [
            OrcaTerminalInfo(
                handle: "term_dead", worktreeId: "wt_dse", worktreePath: "/tmp/dse",
                tabId: "t_dead", leafId: "l_dead", paneKey: "t_dead:l_dead",
                title: "轮次主控", preview: "[agy-rounds] 第 1161 轮开始；唤醒原因 1 条",
                lastOutputAt: nowTS - 3600, connected: true, agentIdentity: "antigravity"
            )
        ]
        let deadScan = OrcaMonitor.scanAgyRounds(
            rootPath: deadRoot.path,
            terminals: staleTerms,
            isPIDAlive: { _ in false },
            now: nowTS
        )
        precondition(deadScan.active.isEmpty, "dead shell.pid agy-round must not count as running from stale terminal scrollback")

        // Multiple PID-less vibe-report statuses on the same active Orca pane enrich without inflating count
        let paneKey = "tab_dse:pane_main"
        var dedupPaneSnap = OrcaSnapshot(); dedupPaneSnap.reachable = true
        dedupPaneSnap.tasks = [
            MonitoredTask(
                id: "orca-mac:main1", host: .mac, hostLabel: "Mac", source: .orcaAgent, status: .running,
                project: "DSE-RSI", title: "DSE 主控", agentOrModel: "antigravity", phaseText: "working",
                logTail: "", startedAt: nowTS - 200, lastActivityAt: nowTS - 10, pid: nil, rssMB: nil,
                cwd: nil, logPath: nil, terminalHandle: "term_main", worktreeId: nil, paneKey: paneKey,
                environment: nil, commandPreview: nil
            )
        ]
        let stOld = AgentStatusItem(
            id: "dse-rsi:p1", project: "DSE-RSI", lane: "phase1-unified", state: .running,
            summary: "旧阶段文案", progress: "", source: "AGY", model: "", host: .mac,
            pid: nil, filePath: nil, cwd: nil, terminalHandle: "term_main", paneKey: paneKey,
            environment: nil, updatedAt: nowTS - 20, expiresAt: nowTS + 300
        )
        let stNew = AgentStatusItem(
            id: "dse-rsi:p2", project: "DSE-RSI", lane: "phase2-sandbox", state: .running,
            summary: "最新阶段文案", progress: "2/4", source: "AGY", model: "", host: .mac,
            pid: nil, filePath: nil, cwd: nil, terminalHandle: "term_main", paneKey: paneKey,
            environment: nil, updatedAt: nowTS - 2, expiresAt: nowTS + 300
        )
        let dedupPaneOut = OrcaMonitor.withBotAlertsAndStatuses(dedupPaneSnap, alerts: [], statuses: [stOld, stNew], now: nowTS)
        precondition(dedupPaneOut.tasks.count == 1 && dedupPaneOut.tasks[0].phaseText.contains("最新阶段文案"), "PID-less statuses on same pane must deduplicate and apply newest")

        // Stale blocked alert auto-superseded by live running retry job of the same jobStem, and full capsule project name
        precondition(OrcaMonitor.jobStem("skv-struct-r1-colab-run") == OrcaMonitor.jobStem("skv-struct-r1-colab-l4-resume"))
        let staleBlockedAlertJSON = try! JSONSerialization.data(withJSONObject: [
            "version": 1, "updated_at": nowTS,
            "items": [
                ["id": "b1", "dedup_key": "skv-struct-r1-colab-run", "source": "agy", "source_label": "AGY", "priority": "urgent", "kind": "blocked", "project": "SpliceKV", "badge": "Splic·卡住", "title": "旧实验失败需关注", "body": "old fail", "created_at": nowTS - 1200],
                ["id": "d1", "dedup_key": "skv-discuss-branch", "source": "agy", "source_label": "AGY", "priority": "urgent", "kind": "discuss", "project": "SpliceKV", "badge": "Splic·讨论", "title": "需主人拍板方向", "body": "choose", "options": ["A", "B"], "created_at": nowTS - 1100]
            ]
        ])
        let retryJob = MonitoredTask(
            id: "agy-job:SpliceKV:skv-struct-r1-colab-l4-resume", host: .mac, hostLabel: "Mac", source: .agyJob, status: .running,
            project: "SpliceKV", title: "skv-struct-r1-colab-l4-resume", agentOrModel: "python", phaseText: "running",
            logTail: "", startedAt: nowTS - 60, lastActivityAt: nowTS - 5, pid: 1234, rssMB: nil,
            cwd: nil, logPath: nil, terminalHandle: nil, worktreeId: nil, paneKey: nil, environment: nil, commandPreview: nil
        )
        var retrySnap = OrcaSnapshot(); retrySnap.reachable = true
        retrySnap.tasks = [retryJob]
        retrySnap.pending = OrcaMonitor.parseBotAlerts(alertsData: staleBlockedAlertJSON, ackData: nil, now: nowTS)
        let retryGrouped = NotchIssue.collectGrouped(orca: retrySnap, quota: NotchQuotaSummary(), mainline: nil, health: NerfReport(), unconfirmedLogins: [], now: nowTS)
        precondition(retryGrouped.problems.isEmpty && retryGrouped.decisions.count == 1, "live retry supersedes stale blocked alert but keeps discuss decision")

        // 5e2) Project-level fold: project back to `active` with progress strictly newer than an old `blocked`
        // alert of a DIFFERENT dedup_key / jobStem folds it; decisions, newer/equal blocks, non-active, paused and
        // missing-timestamp cases keep it.
        do {
            func fAlert(_ id: String, key: String, kind: String = "blocked", at: TimeInterval, options: [String] = [], project: String = "SpliceKV") -> OrcaPendingItem {
                let info = BotAlertInfo(
                    dedupKey: key, source: "agy", sourceLabel: "AGY", urgent: true, badge: "卡住",
                    createdAt: at, expiresAt: nil, stickyPillSec: 0, target: BotAlertTarget(kind: "orca_pane"),
                    kind: kind, project: project, options: options
                )
                return OrcaPendingItem(id: "bot:\(id)", kind: .botAlert, title: "\(project) 旧方向卡住 \(id)", subtitle: "\(project) · AGY",
                                       preview: "等待旧方向数据", updatedAt: at, botAlert: info)
            }
            func fProject(_ kind: String, at: TimeInterval, reported: Bool = true, blocker: String = "", project: String = "SpliceKV") -> AgentProjectSummary {
                let status: TaskStatus = kind == "blocked" ? .blocked : (["waiting", "paused", "idle"].contains(kind) ? .waiting : .running)
                return AgentProjectSummary(
                    id: project.lowercased(), project: OrcaMonitor.canonicalProjectName(project), status: status, statusKind: kind,
                    doing: "新方向三路并行推进", result: "", blocker: blocker, nextStep: "", source: "AGY", host: .mac,
                    pid: nil, filePath: nil, cwd: nil, terminalHandle: nil, paneKey: nil, worktreeId: nil, environment: nil,
                    updatedAt: at, expiresAt: nil, updatedAtReported: reported
                )
            }
            func fLane(_ lane: String, state: TaskStatus = .running, at: TimeInterval, reported: Bool = true) -> AgentStatusItem {
                AgentStatusItem(
                    id: "splicekv:\(lane)", project: "SpliceKV", lane: lane, state: state, summary: "新 lane 推进中", progress: "",
                    source: "AGY", model: "", host: .mac, pid: nil, filePath: nil, cwd: nil, terminalHandle: nil, paneKey: nil,
                    worktreeId: nil, environment: nil, updatedAt: at, expiresAt: nil, updatedAtReported: reported
                )
            }
            func fTask(_ title: String, started: TimeInterval?, status: TaskStatus = .running) -> MonitoredTask {
                MonitoredTask(
                    id: "agy-job:SpliceKV:\(title)", host: .mac, hostLabel: "Mac", source: .agyJob, status: status,
                    project: "SpliceKV", title: title, agentOrModel: "python", phaseText: "running", logTail: "",
                    startedAt: started, lastActivityAt: nowTS - 5, pid: nil, rssMB: nil, cwd: nil, logPath: nil,
                    terminalHandle: nil, worktreeId: nil, paneKey: nil, environment: nil, commandPreview: nil
                )
            }
            func grouped(_ pending: [OrcaPendingItem], projects: [AgentProjectSummary] = [], lanes: [AgentStatusItem] = [],
                         tasks: [MonitoredTask] = [], paused: [String: String] = [:]) -> NotchIssueGroup {
                var s = OrcaSnapshot(); s.reachable = true
                s.pending = pending; s.agentProjects = projects; s.agentStatuses = lanes; s.tasks = tasks
                return NotchIssue.collectGrouped(orca: s, quota: NotchQuotaSummary(), mainline: nil, health: NerfReport(),
                                                 unconfirmedLogins: [], pausedProjects: paused, now: nowTS)
            }
            let tOld = nowTS - 7200
            let threeOld = [
                fAlert("o1", key: "skv-sol-pregpu-audit-r7", at: tOld),
                fAlert("o2", key: "skv-struct-colab-run", at: tOld + 60),
                fAlert("o3", key: "skv-liveness-old-lane", at: tOld + 120),
            ]
            let activeNow = fProject("active", at: nowTS - 600)

            // Real-world shape: three old blocked alerts with distinct dedup_keys + project switched back to active.
            let g1 = grouped(threeOld + [fAlert("d1", key: "skv-discuss-next", kind: "discuss", at: tOld, options: ["A", "B"])],
                             projects: [activeNow])
            precondition(g1.problems.isEmpty, "active project with newer progress folds stale cross-lane blocked alerts")
            precondition(g1.decisions.map(\.id) == ["bot:d1"], "discuss decision is never folded by project progress")

            // `blocked` alert that carries options is a decision and stays.
            let g2 = grouped([fAlert("bo", key: "skv-pick-route", at: tOld, options: ["继续", "回退"])], projects: [activeNow])
            precondition(g2.decisions.map(\.id) == ["bot:bo"], "blocked-with-options decision survives project progress")
            let g2b = grouped([fAlert("dc", key: "skv-dec", kind: "decision", at: tOld)], projects: [activeNow])
            precondition(g2b.decisions.map(\.id) == ["bot:dc"], "decision kind survives project progress")

            // A block raised after (or at the same instant as) the latest progress is a real new block.
            let gNewer = grouped([fAlert("nb", key: "skv-new-lane-gpu", at: nowTS - 300)], projects: [activeNow],
                                 lanes: [fLane("clean-evict-gpu", at: nowTS - 900)], tasks: [fTask("skv-other", started: nowTS - 1000)])
            precondition(gNewer.problems.map(\.id) == ["bot:nb"], "blocked newer than every progress signal stays")
            let gEqual = grouped([fAlert("eq", key: "skv-eq", at: nowTS - 600)], projects: [activeNow])
            precondition(gEqual.problems.map(\.id) == ["bot:eq"], "equal timestamps keep the blocked alert")
            let gMixed = grouped(threeOld + [fAlert("nb", key: "skv-new-lane-gpu", at: nowTS - 300)], projects: [activeNow])
            precondition(gMixed.problems.map(\.id) == ["bot:nb"], "old blocks fold while the fresh block stays")

            // Non-active project summaries, or a reported blocker, never fold.
            for kind in ["blocked", "waiting", "paused", "idle"] {
                let g = grouped([threeOld[0]], projects: [fProject(kind, at: nowTS - 60)], tasks: [fTask("skv-new", started: nowTS - 60)])
                precondition(g.problems.map(\.id) == ["bot:o1"], "\(kind) project summary must not fold the blocked alert")
            }
            let gBlocker = grouped([threeOld[0]], projects: [fProject("active", at: nowTS - 60, blocker: "等 GPU 队列")])
            precondition(gBlocker.problems.map(\.id) == ["bot:o1"], "active summary that still reports a blocker keeps the alert")
            // No project summary at all: running tasks alone do not prove the project switched back to active.
            let gNoSummary = grouped([threeOld[0]], lanes: [fLane("new-lane", at: nowTS - 60)], tasks: [fTask("skv-new", started: nowTS - 60)])
            precondition(gNoSummary.problems.map(\.id) == ["bot:o1"], "no project summary -> no project-level fold")
            // Newest summary wins: an older active summary does not override a newer blocked one.
            let gNewestWins = grouped([threeOld[0]], projects: [fProject("active", at: nowTS - 900), fProject("blocked", at: nowTS - 60)])
            precondition(gNewestWins.problems.map(\.id) == ["bot:o1"], "newest project summary decides active-ness")

            // Owner-paused project (hold.json): folded under 「已暂停」, never treated as active progress.
            let gPaused = grouped([threeOld[0]], projects: [activeNow], paused: [OrcaMonitor.canonicalProjectKey("SpliceKV"): "主人暂停"])
            precondition(gPaused.problems.isEmpty && gPaused.paused.map(\.id) == ["bot:o1"], "paused project keeps the alert in the paused group")

            // Evidence other than the summary's own timestamp: running lane report, or a task started after the alert.
            let staleSummary = fProject("active", at: tOld - 60)
            precondition(grouped([threeOld[0]], projects: [staleSummary]).problems.map(\.id) == ["bot:o1"], "active summary older than the alert alone is not enough")
            precondition(grouped([threeOld[0]], projects: [staleSummary], lanes: [fLane("clean-evict-gpu", at: nowTS - 120)]).problems.isEmpty,
                         "running lane report newer than the alert folds it")
            precondition(grouped([threeOld[0]], projects: [staleSummary], lanes: [fLane("hw-mmu-rtl", state: .done, at: nowTS - 120)]).problems.map(\.id) == ["bot:o1"],
                         "a done lane is not active progress")
            precondition(grouped([threeOld[0]], projects: [staleSummary], tasks: [fTask("skv-new-gpu", started: nowTS - 120)]).problems.isEmpty,
                         "running task started after the alert folds it")
            precondition(grouped([threeOld[0]], projects: [staleSummary], tasks: [fTask("skv-new-gpu", started: nil)]).problems.map(\.id) == ["bot:o1"],
                         "task without startedAt is not evidence")
            precondition(grouped([threeOld[0]], projects: [staleSummary], tasks: [fTask("skv-new-gpu", started: nowTS - 120, status: .blocked)]).problems.map(\.id) == ["bot:o1"],
                         "blocked task is not active progress")

            // Missing / unusable timestamps stay conservative.
            precondition(grouped([threeOld[0]], projects: [fProject("active", at: nowTS, reported: false)]).problems.map(\.id) == ["bot:o1"],
                         "summary without reported updated_at is not evidence")
            precondition(grouped([threeOld[0]], projects: [staleSummary], lanes: [fLane("x", at: nowTS, reported: false)]).problems.map(\.id) == ["bot:o1"],
                         "lane without reported updated_at is not evidence")
            precondition(grouped([fAlert("z0", key: "skv-zero", at: 0)], projects: [activeNow]).problems.map(\.id) == ["bot:z0"],
                         "alert with no created_at is never folded")
            let projNoTS = try! JSONSerialization.data(withJSONObject: ["version": 1, "items": [["id": "splicekv", "project": "SpliceKV", "status": "active"]]])
            let parsedNoTS = OrcaMonitor.parseAgentProjects(data: projNoTS, now: nowTS)
            precondition(parsedNoTS.count == 1 && parsedNoTS[0].updatedAtReported == false && parsedNoTS[0].updatedAt == nowTS)
            precondition(grouped([threeOld[0]], projects: parsedNoTS).problems.map(\.id) == ["bot:o1"], "parsed summary lacking updated_at never folds")
            let projTS = try! JSONSerialization.data(withJSONObject: ["version": 1, "items": [["id": "splicekv", "project": "SpliceKV", "status": "active", "updated_at": nowTS - 60]]])
            let parsedTS = OrcaMonitor.parseAgentProjects(data: projTS, now: nowTS)
            precondition(parsedTS.first?.updatedAtReported == true)
            precondition(grouped(threeOld, projects: parsedTS).problems.isEmpty, "parsed active summary with updated_at folds stale blocks")
            let laneNoTS = try! JSONSerialization.data(withJSONObject: ["version": 1, "items": [["id": "splicekv:l", "project": "SpliceKV", "lane": "l", "state": "running"]]])
            precondition(OrcaMonitor.parseAgentStatuses(data: laneNoTS, now: nowTS).first?.updatedAtReported == false)

            // Scope: other projects' progress and non-blocked kinds are untouched; name aliases resolve like elsewhere.
            precondition(grouped([threeOld[0]], projects: [fProject("active", at: nowTS - 60, project: "DSE-RSI")]).problems.map(\.id) == ["bot:o1"],
                         "another project's progress never folds this project's block")
            precondition(grouped([fAlert("er", key: "skv-err", kind: "error", at: tOld)], projects: [activeNow]).problems.map(\.id) == ["bot:er"],
                         "error alerts are not folded by project-level progress")
            precondition(grouped([fAlert("al", key: "skv-alias", at: tOld, project: "splicekv")], projects: [activeNow]).problems.isEmpty,
                         "project alias normalises to the same canonical key")

            // Same-jobStem rule still works on its own (no project summary needed) and alongside the new rule.
            let sameStem = fAlert("ss", key: "skv-struct-r1-colab-run", at: tOld)
            precondition(grouped([sameStem], tasks: [fTask("skv-struct-r1-colab-l4-resume", started: nowTS - 60)]).problems.isEmpty,
                         "same-jobStem retry still folds without a project summary")
            precondition(grouped([sameStem], projects: [fProject("waiting", at: nowTS - 60)],
                                 tasks: [fTask("skv-struct-r1-colab-l4-resume", started: nowTS - 60)]).problems.isEmpty,
                         "same-jobStem rule is independent of the project-level gate")
        }

        let skvBlockIssue = NotchIssue(
            id: "test-skv-blk", severity: .critical, priorityRank: 1, isDecision: false,
            categoryLabel: "卡住", projectOrSource: "SpliceKV",
            pillHeadline: "SpliceKV 卡住", title: "SpliceKV 需关注", detail: "", sinceAt: nowTS,
            actionLabel: "打开", action: .openTab(.issues)
        )
        precondition(NotchPlainText.shortCriticalCapsulePhrase(for: skvBlockIssue) == "SpliceKV卡住")
        precondition(NotchPlainText.shortProjectTag("DiagRTL") == "DiagRTL")

        // 5f) HUD fontScale support: shared UITheme.scaleKey persistence, capsule width, and panel size scaling
        precondition(NotchHUDController.expandedWidth(fontScale: 1.0) == 680)
        precondition(NotchHUDController.expandedWidth(fontScale: 0.85) == 680)
        precondition(NotchHUDController.expandedWidth(fontScale: 1.3) > 680)
        precondition(NotchHUDController.expandedHeight(for: hTestState, fontScale: 1.3) > NotchHUDController.expandedHeight(for: hTestState, fontScale: 1.0))
        precondition(NotchHUDController.clampedPillFontScale(1.5) == 1.22)
        precondition(NotchHUDController.clampedPillFontScale(0.85) == 0.88)
        let capScaleModel = NotchHUDController.capsuleModel(decisions: [], problems: [skvBlockIssue], runningCount: 3, acknowledgedCount: 0, hasInitialScan: true, orca: retrySnap)
        precondition(NotchHUDController.capsuleLayout(model: capScaleModel, fontScale: 1.3).totalWidth > NotchHUDController.capsuleLayout(model: capScaleModel, fontScale: 1.0).totalWidth)
        let prevDefaultsScale = UserDefaults.standard.object(forKey: UITheme.scaleKey)
        let prevCfgScale = NotchConfig.shared.fontScale
        defer {
            if let prevDefaultsScale {
                UserDefaults.standard.set(prevDefaultsScale, forKey: UITheme.scaleKey)
            } else {
                UserDefaults.standard.removeObject(forKey: UITheme.scaleKey)
            }
            NotchConfig.shared.fontScale = prevCfgScale
        }
        NotchConfig.shared.fontScale = 1.45
        precondition(abs(UITheme.fontScale - 1.45) < 0.001, "NotchConfig.fontScale must sync to UITheme.fontScale")

        // 5g) Quota issue dismissal stability across countdown ticks and UserDefaults persistence until reset
        let resetAt = nowTS + 24_300
        let poolTick1 = NotchPoolQuota(
            id: "plan:Antigravity:3p", shortName: "Agy·3P", fullName: "Antigravity 三方",
            remaining7d: 0, remaining5h: 100, resetText: "6 小时 45 分钟", tint: .red,
            capturedAt: nowTS, resetAt7d: resetAt, resetAt5h: nowTS + 18_000
        )
        let poolTick2 = NotchPoolQuota(
            id: "plan:Antigravity:3p", shortName: "Agy·3P", fullName: "Antigravity 三方",
            remaining7d: 0, remaining5h: 100, resetText: "6 小时 44 分钟", tint: .red,
            capturedAt: nowTS + 60, resetAt7d: resetAt, resetAt5h: nowTS + 18_000
        )
        let poolTick3 = NotchPoolQuota(
            id: "plan:Antigravity:3p", shortName: "Agy·3P", fullName: "Antigravity 三方",
            remaining7d: 0, remaining5h: 100, resetText: "5 小时 45 分钟", tint: .red,
            capturedAt: nowTS + 3_600, resetAt7d: resetAt, resetAt5h: nowTS + 18_000
        )
        let qSum1 = NotchQuotaSummary(overallRemainingPct: 50, tightestPool: poolTick1, pools: [poolTick1])
        let qSum2 = NotchQuotaSummary(overallRemainingPct: 50, tightestPool: poolTick2, pools: [poolTick2])
        let qSum3 = NotchQuotaSummary(overallRemainingPct: 50, tightestPool: poolTick3, pools: [poolTick3])
        let qGrp1 = NotchIssue.collectGrouped(orca: OrcaSnapshot(), quota: qSum1, mainline: nil, health: NerfReport(), unconfirmedLogins: [], now: nowTS)
        let qGrp2NoAck = NotchIssue.collectGrouped(orca: OrcaSnapshot(), quota: qSum2, mainline: nil, health: NerfReport(), unconfirmedLogins: [], now: nowTS + 60)
        let qGrp3NoAck = NotchIssue.collectGrouped(orca: OrcaSnapshot(), quota: qSum3, mainline: nil, health: NerfReport(), unconfirmedLogins: [], now: nowTS + 3_600)
        precondition(qGrp1.problems.count == 1 && qGrp2NoAck.problems.count == 1 && qGrp3NoAck.problems.count == 1)
        let qIssue1 = qGrp1.problems[0]
        precondition(qIssue1.id == "quota-empty:plan:Antigravity:3p:7d")
        precondition(qGrp2NoAck.problems[0].id == qIssue1.id && qGrp3NoAck.problems[0].id == qIssue1.id, "countdown change must not change quota issue id")
        precondition(qIssue1.dismissUntil == resetAt + 120)

        let qExpiries = [qIssue1.id: NotchHUDController.dismissExpiry(for: qIssue1, now: nowTS)]
        let ackAt60 = NotchHUDController.activeDismissedIDs(from: qExpiries, now: nowTS + 60)
        let qGrp2Ack = NotchIssue.collectGrouped(orca: OrcaSnapshot(), quota: qSum2, mainline: nil, health: NerfReport(), unconfirmedLogins: [], dismissedIDs: ackAt60, now: nowTS + 60)
        precondition(qGrp2Ack.problems.isEmpty && qGrp2Ack.acknowledged.map(\.id) == [qIssue1.id], "dismissed quota alert stays acknowledged when countdown ticks")
        let ackBeforeReset = NotchHUDController.activeDismissedIDs(from: qExpiries, now: nowTS + 24_000)
        let qGrp3Ack = NotchIssue.collectGrouped(orca: OrcaSnapshot(), quota: qSum3, mainline: nil, health: NerfReport(), unconfirmedLogins: [], dismissedIDs: ackBeforeReset, now: nowTS + 24_000)
        precondition(qGrp3Ack.problems.isEmpty && qGrp3Ack.acknowledged.count == 1)
        precondition(NotchHUDController.activeDismissedIDs(from: qExpiries, now: nowTS + 24_500).isEmpty, "expired dismissal clears after reset window")

        let suiteName = "vibedeck.selftest.dismiss.\(UUID().uuidString)"
        if let testDefaults = UserDefaults(suiteName: suiteName) {
            defer { testDefaults.removePersistentDomain(forName: suiteName) }
            NotchHUDController.saveDismissedExpiries(
                [qIssue1.id: resetAt + 120, "stale:old": nowTS - 10],
                defaults: testDefaults,
                now: nowTS
            )
            let loaded = NotchHUDController.loadDismissedExpiries(defaults: testDefaults, now: nowTS)
            precondition(loaded[qIssue1.id] == resetAt + 120 && loaded["stale:old"] == nil, "persisted dismissals keep active entries and prune expired ones")
        }

        // 5h) Project split-label parsing, explicit title override, worker dedup/exited exclusion,
        // agent-report project re-attribution, footer/top reconciliation, and stale HANDOFF status gating.
        precondition(OrcaMonitor.canonicalProjectName("Web AI Hub｜修复与内嵌浏览器（已装）", repo: "web-ai-hub") == "Web AI Hub")
        precondition(OrcaMonitor.canonicalProjectKey("Web AI Hub｜修复与内嵌浏览器（已装）", repo: "web-ai-hub") == OrcaMonitor.canonicalProjectKey("web-ai-hub"))
        precondition(OrcaMonitor.isResidentBotProject("★ 总控台｜小雪"))
        precondition(OrcaMonitor.isResidentBotProject("小雪｜常驻助手"))
        precondition(OrcaMonitor.canonicalProjectName("★ DSE＋SpliceKV｜主会话", repo: "dse_harness", title: "DGT｜依赖图架构探索") == "DGT")
        precondition(OrcaMonitor.canonicalProjectName("★ DSE＋SpliceKV｜主会话", repo: "dse_harness", title: "AGY｜上下文与编排模型修复") == "AGY")
        precondition(OrcaMonitor.canonicalProjectName("Swarm mac session collaboration", repo: "dse-harness", title: "hetero_dag｜Gen1负向假说验证") == "hetero_dag")
        precondition(OrcaMonitor.canonicalProjectName("★ DSE＋SpliceKV｜主会话", repo: "dse_harness", title: "pytest -q | head -n 20") == "DSE-RSI", "ASCII shell pipe must not override repo")
        precondition(OrcaMonitor.canonicalProjectName("★ DSE＋SpliceKV｜主会话", repo: "dse_harness", title: "WaveNet｜声学建模") == "WaveNet", "WaveNet must not be blocked by stage prefix guard")
        precondition(!OrcaMonitor.isResidentBotProject("RealProj｜WSL"), "RealProj｜WSL must not match resident bot on right side")
        precondition(ProjectRegistry.repoFromWorkspacePath("/Volumes/remote/project/orca/workspaces/vibedeck/wt1") == "vibedeck")

        let borrowedAgentsJSON = """
        {"ok":true,"result":{"agents":[
          {"orcaSessionId":"s_dgt","agent":"antigravity","state":"working","worktreeId":"e9::/tmp/dse-rsi","paneKey":"tab_shared:pane_dgt","workspace":"★ DSE＋SpliceKV｜主会话","repo":"dse_harness","title":"DGT｜依赖图架构探索","updatedAt":1795701500000},
          {"orcaSessionId":"s_web","agent":"claude","state":"working","worktreeId":"w_web::/Users/xixilys/orca/workspaces/web-ai-hub/larvacean","paneKey":"structured-agent-session-s_web:leaf_1","workspace":"Web AI Hub｜修复与内嵌浏览器（已装）","repo":"web-ai-hub","title":"Web AI Hub｜修复内嵌登录","updatedAt":1795701600000}
        ]}}
        """.data(using: .utf8)
        let borrowedWTJSON = """
        {"ok":true,"result":{"worktrees":[
          {"worktreeId":"w_web::/Users/xixilys/orca/workspaces/web-ai-hub/larvacean","displayName":"Web AI Hub｜修复与内嵌浏览器（已装）","repo":"web-ai-hub","agents":[]}
        ]}}
        """.data(using: .utf8)
        let mixedWorkersJSON = """
        {"ok":true,"result":{"workers":[
          {"dispatchId":"w_dup_struct","taskId":"task_dup","state":"ready","outcome":"in_progress","liveness":"live","agent":"claude/sonnet","terminal":"structworker_123","terminalState":"active","workspace":"w_web::/Users/xixilys/orca/workspaces/web-ai-hub/larvacean"},
          {"dispatchId":"w_settled_outcome","taskId":"task_done","state":"ready","outcome":"succeeded","liveness":"unverifiable","agent":"codex","terminal":"structworker_456","terminalState":"retained","workspace":"w_web::/Users/xixilys/orca/workspaces/web-ai-hub/larvacean"},
          {"dispatchId":"w_exited_ghost","taskId":"task_ghost","state":"ready","outcome":"in_progress","liveness":"exited","agent":"codex","terminal":"structworker_999","terminalState":"retained","workspace":"o_ota::/Volumes/remote/orca/workspaces/ota_counter/wolffish"}
        ]}}
        """.data(using: .utf8)
        let mixedMerged = OrcaMonitor.mergeSnapshot(
            localAgentsJSON: borrowedAgentsJSON, localWorktreesJSON: borrowedWTJSON, localInboxJSON: nil,
            localTerminals: [], localWorkersJSON: mixedWorkersJSON, macLatencyMs: 5, macUpdatedAt: nowTS, agyScan: nil,
            wslOrcaAgentsJSON: nil, wslOrcaWorktreesJSON: nil, wslOrcaInboxJSON: nil, wslOrcaWorkersJSON: nil,
            wslOrcaLatencyMs: nil, wslOrcaUpdatedAt: nil, wslOrcaError: nil, hasWSLEnvironment: false,
            remoteProbes: [:], remoteErrors: [:], remoteUpdatedAt: [:], dismissed: [:], now: nowTS
        )
        precondition(mixedMerged.tasks.count == 2, "structured worker must dedup and exited worker must be dropped, got \(mixedMerged.tasks.count)")
        precondition(mixedMerged.tasks.contains { $0.project == "DGT" } && mixedMerged.tasks.contains { $0.project == "Web AI Hub" })
        precondition(!mixedMerged.tasks.contains { $0.project == "larvacean" || $0.project == "wolffish" })

        let dgtReport = AgentStatusItem(
            id: "dgt:boost", project: "DGT", lane: "boost-theory", state: .running,
            summary: "推演中", progress: "1/3", source: "AGY", model: "", host: .mac,
            pid: nil, filePath: nil, cwd: "/Volumes/remote/project/DGT",
            terminalHandle: nil, paneKey: "tab_shared:pane_dgt", worktreeId: nil, environment: nil,
            updatedAt: nowTS, expiresAt: nowTS + 300
        )
        let reattributed = OrcaMonitor.withBotAlertsAndStatuses(mixedMerged, alerts: [], statuses: [dgtReport], now: nowTS)
        let liveReattributed = NotchHUDController.liveRunningTasks(from: reattributed)
        let collectorSum = reattributed.collectors.filter(\.reachable).map(\.activeCount).reduce(0, +)
        precondition(collectorSum == liveReattributed.count, "footer collector counts must equal top running count")

        let dgtTask = liveReattributed.first(where: { $0.project == "DGT" })!
        let plainDgt = NotchPlainText.plainRunningTaskTitle(dgtTask)
        precondition(plainDgt.label == "依赖图架构探索", "expected concise task label, got \(plainDgt.label)")

        let staleActiveMBJSON = """
        {"generated_at":1800000000,"board":[{"key":"dsersi","name":"DSE-RSI","status_kind":"active","worktree_count":1,"lane_count":0,"active_agents":0,"model_mix":[],"counts":{},"lanes":[],"shell":{"name":"DSE-RSI","status_kind":"active","board":{"now":"旧单测收尾","status":"推进中","status_kind":"active","progress_at":1799990000}}}]}
        """.data(using: .utf8)!
        let staleActiveMB = try! MainlineMonitor.decodeRoot(staleActiveMBJSON)
        let staleCards = NotchHUDController.projectCards(from: OrcaSnapshot(), runningTasks: [], mainline: staleActiveMB, pausedProjects: [:])
        precondition(staleCards.first?.status == .waiting, "0 running tasks & 0 activeAgents must not render green running from static HANDOFF")
    }

    print("新增纯函数、Tab 迁移、Agy/Orca/NotchHUD 自测通过")
    exit(0)
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.run()
