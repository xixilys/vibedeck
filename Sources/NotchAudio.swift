import Cocoa
import Foundation
import UserNotifications
import os

private let audioLog = Logger(subsystem: "io.github.xixilys.vibedeck", category: "audio")

enum NotchSoundMode: String, CaseIterable, Identifiable {
    case all
    case importantOnly
    case muted

    var id: String { rawValue }
    var label: String {
        switch self {
        case .all: return L("全响", "All cues")
        case .importantOnly: return L("仅重要", "Important")
        case .muted: return L("静音", "Muted")
        }
    }
    var iconName: String {
        switch self {
        case .all: return "speaker.wave.2.fill"
        case .importantOnly: return "bell.badge"
        case .muted: return "speaker.slash.fill"
        }
    }
}

enum NotchSoundCue: Int, Comparable {
    case none = 0
    case done = 1
    case discuss = 2
    case alert = 3

    static func < (lhs: NotchSoundCue, rhs: NotchSoundCue) -> Bool {
        lhs.rawValue < rhs.rawValue
    }
}

enum NotchSoundCatalog {
    static let builtinNames: [String] = [
        "Glass", "Hero", "Ping", "Pop", "Funk", "Tink", "Submarine", "Purr", "Sosumi", "Bottle"
    ]
}

/// Deterministic state machine deciding when a snapshot delta or snooze wake-up deserves a chime.
final class NotchAttentionEngine {
    struct ActiveSessionTrack: Equatable {
        var key: String
        var firstSeenAt: TimeInterval
        var label: String
    }

    struct AttentionEvent: Equatable {
        var cue: NotchSoundCue
        var title: String
        var body: String
        var alertID: String?
    }

    private(set) var seeded = false
    private var seenAlertVersions: [String: TimeInterval] = [:]
    private var activeSessions: [String: ActiveSessionTrack] = [:]
    private var lastPlayedAt: [NotchSoundCue: TimeInterval] = [:]
    private let doneCooldown: TimeInterval
    private let urgentCooldown: TimeInterval

    init(doneCooldown: TimeInterval = 15.0, urgentCooldown: TimeInterval = 3.0) {
        self.doneCooldown = doneCooldown
        self.urgentCooldown = urgentCooldown
    }

    func cueForPending(_ item: OrcaPendingItem) -> NotchSoundCue {
        switch item.kind {
        case .botAlert:
            guard let info = item.botAlert else { return .none }
            switch info.sound.lowercased() {
            case "none", "silent": return .none
            case "alert": return .alert
            case "discuss": return .discuss
            case "done": return .done
            default:
                switch info.kind.lowercased() {
                case "blocked", "error": return .alert
                case "discuss", "decision": return .discuss
                case "done": return .done
                default: return info.urgent ? .discuss : .none
                }
            }
        case .approval:
            let sub = (item.subtitle + " " + item.preview).lowercased()
            if sub.contains("error") || sub.contains("blocked") || sub.contains("失败") || sub.contains("卡住") {
                return .alert
            }
            return .discuss
        case .inbox:
            return .discuss
        case .unread:
            return .none
        }
    }

    static func normalizedSessionKey(for task: MonitoredTask) -> String {
        let id = task.id
        for prefix in ["agy-job-rec:", "agy-job-lost:", "agy-job:"] {
            if id.hasPrefix(prefix) { return "job:" + id.dropFirst(prefix.count) }
        }
        for prefix in ["ssh-rec:", "ssh:"] {
            if id.hasPrefix(prefix) { return "ssh:" + id.dropFirst(prefix.count) }
        }
        for prefix in ["worker-rec:", "worker:"] {
            if id.hasPrefix(prefix) { return "worker:" + id.dropFirst(prefix.count) }
        }
        return id
    }

    private func currentRunningSessions(from snapshot: OrcaSnapshot, now: TimeInterval) -> [String: ActiveSessionTrack] {
        var out: [String: ActiveSessionTrack] = [:]
        for agent in snapshot.running {
            let key = "orca:\(agent.id)"
            let label = agent.title.isEmpty ? agent.workspace : agent.title
            out[key] = ActiveSessionTrack(key: key, firstSeenAt: activeSessions[key]?.firstSeenAt ?? now, label: label)
        }
        for task in snapshot.tasks where task.status == .running {
            let key = Self.normalizedSessionKey(for: task)
            let label = task.project.isEmpty ? task.title : "\(task.project) · \(task.title)"
            out[key] = ActiveSessionTrack(key: key, firstSeenAt: activeSessions[key]?.firstSeenAt ?? now, label: label)
        }
        return out
    }

    func evaluate(
        snapshot: OrcaSnapshot,
        now: TimeInterval,
        mode: NotchSoundMode,
        minSessionSec: TimeInterval,
        snoozedIDs: Set<String> = []
    ) -> AttentionEvent? {
        let nextRunning = currentRunningSessions(from: snapshot, now: now)

        if !seeded {
            guard snapshot.updatedAt > 0 else { return nil }
            for item in snapshot.pending {
                seenAlertVersions[item.id] = item.updatedAt
            }
            activeSessions = nextRunning
            seeded = true
            return nil
        }

        var candidates: [AttentionEvent] = []

        // 1) New or updated pending items
        for item in snapshot.pending where !snoozedIDs.contains(item.id) {
            let prev = seenAlertVersions[item.id]
            guard prev == nil || item.updatedAt > prev! else { continue }
            seenAlertVersions[item.id] = item.updatedAt
            let cue = cueForPending(item)
            if cue != .none {
                candidates.append(AttentionEvent(cue: cue, title: item.title, body: item.preview, alertID: item.id))
            }
        }
        if seenAlertVersions.count > 600 {
            let liveIDs = Set(snapshot.pending.map(\.id))
            seenAlertVersions = seenAlertVersions.filter { liveIDs.contains($0.key) || (now - $0.value) < 86400 }
        }

        // 2) Long-running session transitions (exit running -> failed/blocked/waiting/done)
        var outcomeByKey: [String: MonitoredTask] = [:]
        for task in snapshot.tasks + snapshot.recentTasks where task.status != .running {
            outcomeByKey[Self.normalizedSessionKey(for: task)] = task
        }
        if minSessionSec > 0 {
            for (key, track) in activeSessions where nextRunning[key] == nil {
                guard now - track.firstSeenAt >= minSessionSec else { continue }
                if let ended = outcomeByKey[key] {
                    let isBad = (ended.status == .failed || ended.status == .blocked)
                    candidates.append(AttentionEvent(
                        cue: isBad ? .alert : .done,
                        title: track.label,
                        body: ended.phaseText.isEmpty ? (isBad ? L("任务异常中断", "Task blocked or failed") : L("任务已停下", "Task finished")) : ended.phaseText,
                        alertID: nil
                    ))
                } else {
                    candidates.append(AttentionEvent(
                        cue: .done,
                        title: track.label,
                        body: L("会话已结束并等待查看", "Session finished and awaits review"),
                        alertID: nil
                    ))
                }
            }
        }
        activeSessions = nextRunning

        guard let best = candidates.max(by: { $0.cue < $1.cue }), best.cue != .none else { return nil }
        switch mode {
        case .muted:
            return nil
        case .importantOnly:
            guard best.cue >= .discuss else { return nil }
        case .all:
            break
        }

        let cooldown = best.cue == .done ? doneCooldown : urgentCooldown
        if let last = lastPlayedAt[best.cue], (now - last) < cooldown {
            return nil
        }
        lastPlayedAt[best.cue] = now
        return best
    }

    func evaluateSnoozeWake(item: OrcaPendingItem, now: TimeInterval, mode: NotchSoundMode) -> AttentionEvent? {
        guard mode != .muted else { return nil }
        let cue = max(.discuss, cueForPending(item))
        seenAlertVersions[item.id] = item.updatedAt
        lastPlayedAt[cue] = now
        return AttentionEvent(cue: cue, title: item.title, body: item.preview, alertID: item.id)
    }
}

enum NotchSoundPlayer {
    private static var activeSound: NSSound?

    static func play(named name: String, volume: Double) {
        let clamped = Float(min(1.0, max(0.05, volume)))
        let block = {
            let sound = NSSound(named: NSSound.Name(name))
                ?? NSSound(contentsOfFile: "/System/Library/Sounds/\(name).aiff", byReference: true)
            guard let sound else {
                audioLog.notice("sound not found: \(name, privacy: .public)")
                return
            }
            sound.volume = clamped
            activeSound = sound
            sound.play()
        }
        if Thread.isMainThread { block() } else { DispatchQueue.main.async(execute: block) }
    }

    static func play(event: NotchAttentionEngine.AttentionEvent, config: NotchConfig) {
        let soundName: String
        switch event.cue {
        case .none: return
        case .done: soundName = config.doneSound
        case .discuss: soundName = config.discussSound
        case .alert: soundName = config.alertSound
        }
        play(named: soundName, volume: config.soundVolume)
        sendBannerIfEnabled(title: event.title, body: event.body, enabled: config.systemBannerEnabled)
    }

    static func sendBannerIfEnabled(title: String, body: String, enabled: Bool) {
        guard enabled, !NSApp.isActive else { return }
        let content = UNMutableNotificationContent()
        content.title = title
        if !body.isEmpty { content.body = body }
        // Sound is played directly by NotchSoundPlayer so the user never hears a double chime.
        content.sound = nil
        let req = UNNotificationRequest(identifier: "vg.hud.\(UUID().uuidString)", content: content, trigger: nil)
        UNUserNotificationCenter.current().add(req)
    }
}
