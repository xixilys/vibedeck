import Foundation

/// External multi-project registry loaded from `~/.config/vibedeck/projects.json`
/// (or `VIBEDECK_PROJECTS_CONFIG`), plus per-repo `.vibedeck.json` discovery.
/// Keeps VibeDeck core free of per-project hardcoded names, aliases, or path rules.
final class ProjectRegistry {
    struct ProjectDefinition: Equatable {
        var key: String
        var name: String
        var aliases: [String]
        var prefixes: [String]
        var pathHints: [String]
        var anchor: String?
    }

    struct Snapshot: Equatable {
        var projects: [ProjectDefinition]
        var ignoredBots: Set<String>

        static let empty = Snapshot(projects: [], ignoredBots: [])
    }

    static let shared = ProjectRegistry()

    private static let builtInIgnoredBots: Set<String> = [
        "其他", "other", "general", "wsl其他", "bot", "bots", "orca", "xixilys", "wsl"
    ]
    private static let genericRawTokens: Set<String> = [
        "", "xixilys", "wsl", "remote", "localhost", "mac", "其他", "other", "general"
    ]
    private static let genericCategoryPrefixes: Set<String> = [
        "科研", "开发", "测试", "实验", "项目", "工作", "杂项", "日常", "工具", "文档", "运维", "临时",
        "总控台", "主控台",
        "research", "dev", "development", "test", "work", "project", "misc", "general", "ops", "admin"
    ]
    private static let genericStagePrefixes: [String] = [
        "phase", "step", "stage", "wave", "round", "sprint", "第"
    ]
    private static let decorativePrefixChars = CharacterSet(charactersIn: "★☆•●◆▪·").union(.whitespacesAndNewlines)

    private let lock = NSLock()
    private var cachedURL: URL?
    private var cachedMtime: TimeInterval = -1
    private var cachedSize: Int64 = -1
    private var cachedSnapshot: Snapshot = .empty
    private var overrideSnapshot: Snapshot? = nil

    static func configURL() -> URL {
        if let raw = ProcessInfo.processInfo.environment["VIBEDECK_PROJECTS_CONFIG"]?
            .trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty {
            return URL(fileURLWithPath: (raw as NSString).expandingTildeInPath)
        }
        return FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".config/vibedeck/projects.json")
    }

    static func compactToken(_ raw: String) -> String {
        raw.lowercased().filter { $0 != " " && $0 != "\t" && $0 != "-" && $0 != "_" && $0 != "·" && $0 != "/" }
    }

    private static func stripLeadingDecorations(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        while let first = s.unicodeScalars.first, decorativePrefixChars.contains(first) {
            s.unicodeScalars.removeFirst()
        }
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Split `<project>｜<task>` (default) vs legacy `<category>｜<project>` (when left side is a generic category).
    static func parseSplitLabel(_ raw: String) -> (preferred: String, secondary: String?, left: String?, right: String?) {
        let cleaned = stripLeadingDecorations(raw)
        guard !cleaned.isEmpty else { return ("", nil, nil, nil) }
        guard let idx = cleaned.firstIndex(where: { $0 == "｜" || $0 == "|" }) else {
            return (cleaned, nil, cleaned, nil)
        }
        let left = stripLeadingDecorations(String(cleaned[..<idx]))
        let right = cleaned[cleaned.index(after: idx)...].trimmingCharacters(in: .whitespacesAndNewlines)
        if left.isEmpty {
            return (right, nil, nil, right.isEmpty ? nil : right)
        }
        if right.isEmpty {
            return (left, nil, left, nil)
        }
        if genericCategoryPrefixes.contains(left.lowercased()) {
            return (right, left, left, right)
        }
        return (left, right, left, right)
    }

    private static func isGenericStageLabel(_ low: String) -> Bool {
        if low.hasPrefix("第") {
            let rest = low.dropFirst()
            if let first = rest.first, first.isNumber || "一二三四五六七八九十百".contains(first) || rest.hasPrefix(" ") {
                return true
            }
        }
        for pref in genericStagePrefixes where pref != "第" && low.hasPrefix(pref) {
            let tail = low.dropFirst(pref.count)
            if tail.isEmpty { return true }
            if let ch = tail.first, ch.isNumber || ch == " " || ch == "-" || ch == "_" {
                return true
            }
        }
        return false
    }

    /// Extract explicit `<Project>｜<Task>` tag from a session/task title, rejecting categories, shell pipes, sentences, and multi-project headers.
    static func extractExplicitTitleProject(_ title: String?, in snap: Snapshot? = nil) -> String? {
        guard let title else { return nil }
        let cleaned = stripLeadingDecorations(title)
        guard let idx = cleaned.firstIndex(where: { $0 == "｜" || $0 == "|" }) else { return nil }
        let sep = cleaned[idx]
        let left = stripLeadingDecorations(String(cleaned[..<idx]))
        let right = stripLeadingDecorations(String(cleaned[cleaned.index(after: idx)...]))
        guard !left.isEmpty, !right.isEmpty else { return nil }

        let cand: String
        if genericCategoryPrefixes.contains(left.lowercased()) {
            cand = right
        } else {
            cand = left
        }
        guard cand.count <= 32 else { return nil }
        let low = cand.lowercased()
        if genericCategoryPrefixes.contains(low) || genericRawTokens.contains(low) { return nil }
        if isGenericStageLabel(low) { return nil }
        if cand.hasPrefix(">") || cand.hasPrefix("❯") || cand.hasPrefix("➜") { return nil }
        let forbiddenChars = CharacterSet(charactersIn: "＋+、/,，？?。！!：:")
        if cand.rangeOfCharacter(from: forbiddenChars) != nil { return nil }
        // Guard ASCII `|` against shell pipes / option bars like `"pytest -q | head -n 20"` or `"Option A | Option B"`.
        if sep == "|" {
            let hasWhitespace = cand.rangeOfCharacter(from: .whitespacesAndNewlines) != nil
            if cand.contains(" -") || (hasWhitespace && (snap == nil || matchProject(cand, in: snap!) == nil)) {
                return nil
            }
        }
        return cand
    }

    /// Infer repository/project token from structured workspace paths (most specific marker first).
    static func repoFromWorkspacePath(_ path: String?) -> String? {
        guard let path = path?.trimmingCharacters(in: .whitespacesAndNewlines), !path.isEmpty else { return nil }
        let parts = path.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        for (i, seg) in parts.enumerated() where seg.lowercased() == "arr-wt" && i + 1 < parts.count {
            return parts[i + 1]
        }
        for (i, seg) in parts.enumerated() where seg.lowercased() == "arr-e2e-bench" && i + 1 < parts.count {
            let next = parts[i + 1]
            if !next.hasPrefix("arr_home") && next != "three_arm_eval" && next != "holdouts" {
                return next
            }
        }
        for (i, seg) in parts.enumerated() where seg.lowercased() == "workspaces" && i + 1 < parts.count {
            let next = parts[i + 1]
            if next.lowercased() == "repo", i + 2 < parts.count {
                return parts[i + 2]
            }
            return next
        }
        for (i, seg) in parts.enumerated() {
            let low = seg.lowercased()
            if (low == "project" || low == "projects"), i + 1 < parts.count {
                let next = parts[i + 1]
                if !next.hasPrefix(".") {
                    return next
                }
            }
        }
        return nil
    }

    static func isGenericProjectToken(_ raw: String) -> Bool {
        genericRawTokens.contains(raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
    }

    private static func fallbackKey(_ name: String) -> String {
        let tok = compactToken(name)
        return tok.isEmpty ? name.lowercased() : tok
    }

    static func parse(data: Data?) -> Snapshot {
        guard let data,
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return .empty
        }
        var projects: [ProjectDefinition] = []
        for item in (root["projects"] as? [[String: Any]]) ?? [] {
            let rawName = (item["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let rawKey = (item["key"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let name = rawName.isEmpty ? rawKey : rawName
            guard !name.isEmpty else { continue }
            let key = (rawKey.isEmpty ? name : rawKey).lowercased()
            let aliases = ((item["aliases"] as? [String]) ?? [])
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            let prefixes = ((item["prefixes"] as? [String]) ?? [])
                .map { $0.trimmingCharacters(in: .newlines).lowercased() }
                .filter { !$0.isEmpty }
            let pathHints = ((item["path_hints"] as? [String]) ?? [])
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
                .filter { !$0.isEmpty }
            let rawAnchor = (item["anchor"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let anchor: String? = rawAnchor.isEmpty ? nil : (rawAnchor as NSString).expandingTildeInPath
            projects.append(ProjectDefinition(
                key: key,
                name: name,
                aliases: aliases,
                prefixes: prefixes,
                pathHints: pathHints,
                anchor: anchor
            ))
        }
        let ignored = Set(
            ((root["ignored_bots"] as? [String]) ?? [])
                .map { compactToken($0) }
                .filter { !$0.isEmpty }
        )
        return Snapshot(projects: projects, ignoredBots: ignored)
    }

    func currentSnapshot() -> Snapshot {
        lock.lock()
        if let ov = overrideSnapshot {
            lock.unlock()
            return ov
        }
        let url = Self.configURL()
        let attrs = try? FileManager.default.attributesOfItem(atPath: url.path)
        let mtime = (attrs?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? -1
        let size = (attrs?[.size] as? NSNumber)?.int64Value ?? -1
        if cachedURL == url && cachedMtime == mtime && cachedSize == size {
            let snap = cachedSnapshot
            lock.unlock()
            return snap
        }
        lock.unlock()

        let loaded = Self.parse(data: try? Data(contentsOf: url))

        lock.lock()
        // Do not overwrite an active temporary test override injected concurrently.
        if overrideSnapshot == nil {
            cachedURL = url
            cachedMtime = mtime
            cachedSize = size
            cachedSnapshot = loaded
        }
        let result = overrideSnapshot ?? loaded
        lock.unlock()
        return result
    }

    /// Deterministically replace the active registry in `--selftest` without touching user files.
    @discardableResult
    func withTemporaryRegistry<T>(_ snapshot: Snapshot, _ body: () -> T) -> T {
        lock.lock()
        let prev = overrideSnapshot
        overrideSnapshot = snapshot
        lock.unlock()
        defer {
            lock.lock()
            overrideSnapshot = prev
            lock.unlock()
        }
        return body()
    }

    private static func readRepoMarker(cwd: String?) -> (key: String, name: String)? {
        guard let cwd, !cwd.isEmpty else { return nil }
        let fm = FileManager.default
        var cur = URL(fileURLWithPath: (cwd as NSString).expandingTildeInPath)
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: cur.path, isDirectory: &isDir) else { return nil }
        if !isDir.boolValue { cur.deleteLastPathComponent() }

        for _ in 0..<6 {
            let marker = cur.appendingPathComponent(".vibedeck.json")
            if let data = try? Data(contentsOf: marker),
               let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let name = (obj["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
               !name.isEmpty {
                let rawKey = (obj["key"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let key = rawKey.isEmpty ? name.lowercased() : rawKey.lowercased()
                return (key, name)
            }
            if fm.fileExists(atPath: cur.appendingPathComponent(".git").path) {
                break
            }
            let parent = cur.deletingLastPathComponent()
            if parent.path == cur.path { break }
            cur = parent
        }
        return nil
    }

    private static func matchProject(_ candidate: String, in snap: Snapshot) -> (key: String, name: String)? {
        let tok = Self.compactToken(candidate)
        let low = candidate.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !tok.isEmpty || !low.isEmpty else { return nil }
        for proj in snap.projects {
            if tok == Self.compactToken(proj.key)
                || tok == Self.compactToken(proj.name)
                || proj.aliases.contains(where: { Self.compactToken($0) == tok })
                || proj.prefixes.contains(where: { low.hasPrefix($0) }) {
                return (proj.key, proj.name)
            }
        }
        return nil
    }

    func resolve(
        _ raw: String,
        repo: String? = nil,
        hint: String? = nil,
        cwd: String? = nil,
        title: String? = nil,
        stripPrefix: (String) -> String,
        snapshot: Snapshot? = nil
    ) -> (key: String, name: String) {
        let snap = snapshot ?? currentSnapshot()

        // 1) Explicit `<Project>｜<Task>` in session/task title overrides borrowed workspaces/repos.
        if let titleProj = Self.extractExplicitTitleProject(title, in: snap) {
            if let matched = Self.matchProject(titleProj, in: snap) {
                return matched
            }
            return (Self.fallbackKey(titleProj), titleProj)
        }

        // 2) Registry match on parsed workspace/repo/path candidates.
        let split = Self.parseSplitLabel(raw)
        var candidates: [String] = []
        func appendCandidate(_ s: String?) {
            guard let t = s?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty else { return }
            if !candidates.contains(t) { candidates.append(t) }
        }
        let prefHasCombo = split.preferred.contains("＋") || split.preferred.contains("+")
        if !split.preferred.isEmpty && !prefHasCombo {
            appendCandidate(split.preferred)
            if split.preferred.contains("/") {
                let segs = split.preferred.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
                if let first = segs.first {
                    if first.lowercased() == "repo", segs.count >= 2 {
                        appendCandidate(segs[1])
                    } else {
                        appendCandidate(first)
                    }
                }
            }
        }
        appendCandidate(split.secondary)
        let trimmedRaw = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedRaw.isEmpty && !trimmedRaw.contains("＋") && !trimmedRaw.contains("+") {
            appendCandidate(trimmedRaw)
        }
        if let r = repo?.trimmingCharacters(in: .whitespacesAndNewlines),
           !r.isEmpty, r != ".", r.lowercased() != "repo" {
            appendCandidate(r)
            appendCandidate(Self.parseSplitLabel(r).preferred)
        }
        if let pathRepo = Self.repoFromWorkspacePath(cwd) {
            appendCandidate(pathRepo)
        }

        for candidate in candidates {
            if let matched = Self.matchProject(candidate, in: snap) {
                return matched
            }
        }

        // 3) Per-repo `.vibedeck.json` marker.
        if let marker = Self.readRepoMarker(cwd: cwd) {
            return marker
        }

        // 4) Path hints when raw label is generic.
        if let hint, !hint.isEmpty, Self.isGenericProjectToken(split.preferred) {
            let lowHint = hint.lowercased()
            for proj in snap.projects {
                if proj.pathHints.contains(where: { lowHint.contains($0) }) {
                    return (proj.key, proj.name)
                }
            }
        }

        // 5) Clean normalized fallback.
        let cleanPreferred: String? = {
            guard !split.preferred.isEmpty,
                  !Self.isGenericProjectToken(split.preferred),
                  !prefHasCombo else { return nil }
            if split.preferred.contains("/") {
                let segs = split.preferred.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
                if let first = segs.first {
                    return (first.lowercased() == "repo" && segs.count >= 2) ? segs[1] : first
                }
            }
            return split.preferred
        }()
        let cleanRepo: String? = {
            guard let r = repo?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !r.isEmpty, r != ".", r.lowercased() != "repo",
                  !Self.isGenericProjectToken(r) else { return nil }
            let p = Self.parseSplitLabel(r).preferred
            return p.isEmpty ? nil : p
        }()
        let chosen = cleanPreferred
            ?? cleanRepo
            ?? Self.repoFromWorkspacePath(cwd)
            ?? (split.preferred.isEmpty ? trimmedRaw : split.preferred)
        guard !chosen.isEmpty else { return ("", "") }
        return (Self.fallbackKey(chosen), chosen)
    }

    func isResidentBot(
        _ raw: String,
        stripPrefix: (String) -> String,
        snapshot: Snapshot? = nil
    ) -> Bool {
        let snap = snapshot ?? currentSnapshot()
        let split = Self.parseSplitLabel(raw)
        let stripped = stripPrefix(raw).trimmingCharacters(in: .whitespacesAndNewlines)
        let tokens = [
            Self.compactToken(raw),
            Self.compactToken(stripped),
            Self.compactToken(split.preferred),
            split.left.map(Self.compactToken) ?? ""
        ].filter { !$0.isEmpty }
        let blocked = Self.builtInIgnoredBots.union(snap.ignoredBots)
        return tokens.contains { blocked.contains($0) }
    }
}
