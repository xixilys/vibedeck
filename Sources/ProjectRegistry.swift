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

    func resolve(
        _ raw: String,
        repo: String? = nil,
        hint: String? = nil,
        cwd: String? = nil,
        stripPrefix: (String) -> String,
        snapshot: Snapshot? = nil
    ) -> (key: String, name: String) {
        let snap = snapshot ?? currentSnapshot()
        var candidates: [String] = []
        if let r = repo?.trimmingCharacters(in: .whitespacesAndNewlines), !r.isEmpty, r != "." {
            candidates.append(r)
            candidates.append(stripPrefix(r))
        }
        let strippedRaw = stripPrefix(raw)
        if !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            candidates.append(raw)
            candidates.append(strippedRaw)
        }

        for candidate in candidates {
            let tok = Self.compactToken(candidate)
            let low = candidate.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            for proj in snap.projects {
                if tok == Self.compactToken(proj.key)
                    || tok == Self.compactToken(proj.name)
                    || proj.aliases.contains(where: { Self.compactToken($0) == tok })
                    || proj.prefixes.contains(where: { low.hasPrefix($0) }) {
                    return (proj.key, proj.name)
                }
            }
        }

        if let marker = Self.readRepoMarker(cwd: cwd) {
            return marker
        }

        if let hint, !hint.isEmpty, Self.genericRawTokens.contains(strippedRaw.lowercased()) {
            let lowHint = hint.lowercased()
            for proj in snap.projects {
                if proj.pathHints.contains(where: { lowHint.contains($0) }) {
                    return (proj.key, proj.name)
                }
            }
        }

        if !strippedRaw.isEmpty {
            return (strippedRaw.lowercased(), strippedRaw)
        }
        if let r = repo?.trimmingCharacters(in: .whitespacesAndNewlines), !r.isEmpty, r != "." {
            let sr = stripPrefix(r)
            return (sr.lowercased(), sr)
        }
        return ("", "")
    }

    func isResidentBot(
        _ raw: String,
        stripPrefix: (String) -> String,
        snapshot: Snapshot? = nil
    ) -> Bool {
        let snap = snapshot ?? currentSnapshot()
        let stripped = stripPrefix(raw).trimmingCharacters(in: .whitespacesAndNewlines)
        let compact = Self.compactToken(stripped)
        let fullCompact = Self.compactToken(raw)
        let blocked = Self.builtInIgnoredBots.union(snap.ignoredBots)
        return blocked.contains(compact) || blocked.contains(fullCompact)
    }
}
