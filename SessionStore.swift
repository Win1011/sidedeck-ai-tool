import Cocoa
import WebKit
import QuartzCore
import Darwin
import SQLite3

// Local session and quota reads. Moved unchanged from main.swift.
extension AppDelegate {
    func readStyles() -> [String: Any] {
        guard let data = try? Data(contentsOf: stylesURL),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [:] }
        return obj
    }

    func writeStyles(_ styles: [String: Any]) {
        if let data = try? JSONSerialization.data(withJSONObject: styles, options: [.prettyPrinted]) {
            try? data.write(to: stylesURL)
        }
    }

    func readLsConfig() -> (String, String)? {
        if let data = try? Data(contentsOf: configURL),
           let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let addr = obj["address"] as? String, !addr.isEmpty {
            return (addr, (obj["csrf"] as? String) ?? "")
        }
        if let addr = ProcessInfo.processInfo.environment["ANTIGRAVITY_LS_ADDRESS"], !addr.isEmpty {
            return (addr, ProcessInfo.processInfo.environment["ANTIGRAVITY_CSRF_TOKEN"] ?? "")
        }
        return nil
    }

    func callAntigravity(method: String, body: [String: Any]) async -> [String: Any] {
        guard let (addr, csrf) = readLsConfig() else {
            return ["error": "未找到 Antigravity 语言服务。打开 Antigravity 并启用 SideDeck bridge 后，会把本机地址写入 ~/.config/sidedeck/config.json。"]
        }
        guard let url = URL(string: "http://\(addr)/product.v1.ConversationService/\(method)") else {
            return ["error": "Invalid address"]
        }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 4
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("1", forHTTPHeaderField: "Connect-Protocol-Version")
        if !csrf.isEmpty { req.setValue(csrf, forHTTPHeaderField: "x-antigravity-csrf-token") }
        req.httpBody = try? JSONSerialization.data(withJSONObject: body)
        do {
            let (data, resp) = try await URLSession.shared.data(for: req)
            if let http = resp as? HTTPURLResponse, http.statusCode >= 400 {
                return ["error": "HTTP \(http.statusCode)"]
            }
            return (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
        } catch {
            return ["error": error.localizedDescription]
        }
    }

    // Dynamically find the newest ~/.codex/state_*.sqlite so Codex schema upgrades (state_5 -> state_6+) never break SideDeck
    func latestCodexStateDBPath() -> String {
        let codexDir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex", isDirectory: true)
        if let files = try? FileManager.default.contentsOfDirectory(
            at: codexDir,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) {
            let candidates = files.filter { u in
                let n = u.lastPathComponent
                return n.hasPrefix("state_") && n.hasSuffix(".sqlite")
            }
            if let best = candidates.max(by: { a, b in
                let ma = (try? a.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                let mb = (try? b.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                return ma < mb
            }) {
                return best.path
            }
        }
        return codexDir.appendingPathComponent("state_5.sqlite").path
    }

    func loadCodexSessions() -> [[String: Any]] {
        var byId: [String: [String: Any]] = [:]
        let isoFmt = ISO8601DateFormatter()

        // 1. Primary: read latest non-archived threads from newest ~/.codex/state_*.sqlite
        let dbPath = latestCodexStateDBPath()
        var db: OpaquePointer?
        if sqlite3_open_v2(dbPath, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK, let db = db {
            defer { sqlite3_close(db) }
            let sql = "SELECT id, title, first_user_message, updated_at, cwd FROM threads WHERE archived = 0 ORDER BY updated_at DESC LIMIT 40;"
            var stmt: OpaquePointer?
            if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt = stmt {
                defer { sqlite3_finalize(stmt) }
                while sqlite3_step(stmt) == SQLITE_ROW {
                    let id = sqlite3_column_text(stmt, 0).map { String(cString: $0) } ?? ""
                    if id.isEmpty { continue }
                    let rawTitle = sqlite3_column_text(stmt, 1).map { String(cString: $0) } ?? ""
                    let firstMsg = sqlite3_column_text(stmt, 2).map { String(cString: $0) } ?? ""
                    let updatedSec = sqlite3_column_int64(stmt, 3)
                    let cwd = sqlite3_column_text(stmt, 4).map { String(cString: $0) } ?? ""
                    let projectName = cwd.isEmpty ? "" : URL(fileURLWithPath: cwd).lastPathComponent
                    let cleanTitle = rawTitle.trimmingCharacters(in: .whitespacesAndNewlines)
                    let fallbackTitle = firstMsg.trimmingCharacters(in: .whitespacesAndNewlines)
                    let finalTitle: String
                    if !cleanTitle.isEmpty {
                        finalTitle = String(cleanTitle.prefix(48))
                    } else if !fallbackTitle.isEmpty {
                        finalTitle = String(fallbackTitle.prefix(48))
                    } else {
                        finalTitle = "Codex \(id.prefix(6))"
                    }
                    let iso = updatedSec > 0 ? isoFmt.string(from: Date(timeIntervalSince1970: TimeInterval(updatedSec))) : ""
                    byId[id] = [
                        "key": "codex:" + id,
                        "id": id,
                        "source": "codex",
                        "title": finalTitle,
                        "summary": fallbackTitle,
                        "projectId": projectName,
                        "cwd": cwd,
                        "updatedAt": iso,
                        "running": false,
                        "pinned": false
                    ]
                }
            }
        }

        // 2. Supplement with session_index.jsonl if sqlite missed anything
        let jsonlPath = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex/session_index.jsonl")
        if let content = try? String(contentsOf: jsonlPath, encoding: .utf8) {
            for line in content.split(separator: "\n") {
                guard let data = line.data(using: .utf8),
                      let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                      let id = obj["id"] as? String,
                      byId[id] == nil else { continue }
                byId[id] = [
                    "key": "codex:" + id,
                    "id": id,
                    "source": "codex",
                    "title": (obj["thread_name"] as? String) ?? "Codex",
                    "updatedAt": (obj["updated_at"] as? String) ?? "",
                    "running": false,
                    "pinned": false
                ]
            }
        }

        return Array(byId.values.sorted { (($0["updatedAt"] as? String) ?? "") > (($1["updatedAt"] as? String) ?? "") }.prefix(40))
    }

    // Claude encodes a project path by turning "/" into "-". Strip this user's home, not a hardcoded name.
    func claudeProjectLabel(_ rawName: String) -> String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        func dashed(_ path: String) -> String {
            "-" + path.split(separator: "/").map(String.init).joined(separator: "-") + "-"
        }
        let documents = (home as NSString).appendingPathComponent("Documents")
        let clean = rawName
            .replacingOccurrences(of: dashed(documents), with: "")
            .replacingOccurrences(of: dashed(home), with: "")
            .trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        return clean.isEmpty ? "Claude" : clean
    }

    func loadClaudeSessions() -> [[String: Any]] {
        let base = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude/projects", isDirectory: true)
        guard let projDirs = try? FileManager.default.contentsOfDirectory(at: base, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) else {
            return []
        }
        var candidates: [(url: URL, mod: Date, projName: String)] = []
        for dir in projDirs {
            let projName = claudeProjectLabel(dir.lastPathComponent)
            guard let files = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.contentModificationDateKey], options: [.skipsHiddenFiles]) else { continue }
            for f in files where f.pathExtension == "jsonl" {
                let mod = (try? f.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                candidates.append((f, mod, projName))
            }
        }
        candidates.sort { $0.mod > $1.mod }
        let isoFmt = ISO8601DateFormatter()
        var out: [[String: Any]] = []
        for item in candidates.prefix(25) {
            let id = item.url.deletingPathExtension().lastPathComponent
            var title = item.projName
            if let fh = try? FileHandle(forReadingFrom: item.url) {
                defer { try? fh.close() }
                if let head = try? fh.read(upToCount: 4096), let text = String(data: head, encoding: .utf8) {
                    for line in text.split(separator: "\n") {
                        if let d = line.data(using: .utf8),
                           let obj = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
                           let content = obj["content"] as? String {
                            let t = content.trimmingCharacters(in: .whitespacesAndNewlines)
                            if !t.isEmpty { title = String(t.prefix(42)); break }
                        }
                    }
                }
            }
            out.append([
                "key": "claude:" + id,
                "id": id,
                "source": "claude",
                "title": title,
                "summary": "Claude Code · \(item.projName)",
                "projectId": item.projName,
                "updatedAt": isoFmt.string(from: item.mod),
                "running": false,
                "pinned": false,
                "starred": false
            ])
        }
        return out
    }

    func loadGenericDirSessions(source: String, label: String, dirPath: String, appName: String) -> [[String: Any]] {
        let expanded = (dirPath as NSString).expandingTildeInPath
        let rootURL = URL(fileURLWithPath: expanded)
        guard FileManager.default.fileExists(atPath: expanded) else { return [] }
        guard let enumerator = FileManager.default.enumerator(
            at: rootURL,
            includingPropertiesForKeys: [.contentModificationDateKey, .isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else { return [] }

        var candidates: [(url: URL, mod: Date)] = []
        for case let fileURL as URL in enumerator {
            let ext = fileURL.pathExtension.lowercased()
            if ext != "jsonl" && ext != "json" && ext != "md" { continue }
            if fileURL.lastPathComponent.hasPrefix("local-exec") || fileURL.lastPathComponent.contains("credential") || fileURL.lastPathComponent.contains("gate") { continue }
            let vals = try? fileURL.resourceValues(forKeys: [.contentModificationDateKey, .isRegularFileKey])
            if vals?.isRegularFile != true { continue }
            candidates.append((fileURL, vals?.contentModificationDate ?? .distantPast))
        }
        candidates.sort { $0.mod > $1.mod }
        let isoFmt = ISO8601DateFormatter()
        var out: [[String: Any]] = []
        for item in candidates.prefix(20) {
            let id = item.url.deletingPathExtension().lastPathComponent
            var title = id
            if let fh = try? FileHandle(forReadingFrom: item.url) {
                defer { try? fh.close() }
                if let head = try? fh.read(upToCount: 2048), let txt = String(data: head, encoding: .utf8) {
                    for line in txt.split(separator: "\n").prefix(5) {
                        if let d = line.data(using: .utf8),
                           let obj = try? JSONSerialization.jsonObject(with: d) as? [String: Any] {
                            let cand = (obj["title"] as? String) ?? (obj["name"] as? String) ?? (obj["content"] as? String) ?? (obj["prompt"] as? String) ?? ""
                            let clean = cand.trimmingCharacters(in: .whitespacesAndNewlines)
                            if !clean.isEmpty { title = String(clean.prefix(40)); break }
                        }
                    }
                }
            }
            let parentName = item.url.deletingLastPathComponent().lastPathComponent
            out.append([
                "key": "\(source):\(id)",
                "id": id,
                "source": source,
                "appName": appName,
                "title": title,
                "summary": "\(label) · \(parentName)",
                "projectId": label,
                "updatedAt": isoFmt.string(from: item.mod),
                "running": false,
                "pinned": false,
                "starred": false,
                "archived": false
            ])
        }
        return out
    }

    func loadAntigravityProjectMeta() -> (names: [String: String], cwds: [String: String]) {
        var names: [String: String] = [:]
        var cwds: [String: String] = [:]
        let dbPath = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".gemini/antigravity/conversation_summaries.db").path
        var db: OpaquePointer?
        guard sqlite3_open_v2(dbPath, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK, let db = db else {
            return (names, cwds)
        }
        defer { sqlite3_close(db) }

        // 1. Read workspace_uris from conversation_summaries -> real folder path & basename
        let sql1 = "SELECT DISTINCT project_id, workspace_uris FROM conversation_summaries WHERE project_id != '' AND workspace_uris != '';"
        var s1: OpaquePointer?
        if sqlite3_prepare_v2(db, sql1, -1, &s1, nil) == SQLITE_OK, let s1 = s1 {
            defer { sqlite3_finalize(s1) }
            while sqlite3_step(s1) == SQLITE_ROW {
                let pid = sqlite3_column_text(s1, 0).map { String(cString: $0) } ?? ""
                let urisStr = sqlite3_column_text(s1, 1).map { String(cString: $0) } ?? ""
                if pid.isEmpty || urisStr.isEmpty { continue }
                if let d = urisStr.data(using: .utf8),
                   let arr = try? JSONSerialization.jsonObject(with: d) as? [String],
                   let first = arr.first,
                   let u = URL(string: first) {
                    let path = u.path
                    if !path.isEmpty {
                        cwds[pid] = path
                        let base = u.lastPathComponent
                        if !base.isEmpty && names[pid] == nil {
                            names[pid] = base
                        }
                    }
                }
            }
        }

        // 2. Read exact project display names from conversations_fts (covers projects that are not tied to a workspace folder)
        let sql2 = "SELECT DISTINCT cs.project_id, f.project, f.workspace FROM conversation_summaries cs JOIN conversations_fts f ON cs.conversation_id = f.conversation_id WHERE cs.project_id != '' AND (f.project != '' OR f.workspace != '');"
        var s2: OpaquePointer?
        if sqlite3_prepare_v2(db, sql2, -1, &s2, nil) == SQLITE_OK, let s2 = s2 {
            defer { sqlite3_finalize(s2) }
            while sqlite3_step(s2) == SQLITE_ROW {
                let pid = sqlite3_column_text(s2, 0).map { String(cString: $0) } ?? ""
                let proj = sqlite3_column_text(s2, 1).map { String(cString: $0) }?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let ws = sqlite3_column_text(s2, 2).map { String(cString: $0) }?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                if pid.isEmpty { continue }
                if !proj.isEmpty { names[pid] = proj }
                else if !ws.isEmpty && names[pid] == nil { names[pid] = ws }
            }
        }
        return (names, cwds)
    }

    func loadAllSessions(includeArchived: Bool = false) async -> [String: Any] {
        let agyMeta = loadAntigravityProjectMeta()
        let agyRes = await callAntigravity(method: "ListConversations", body: ["pageSize": 100, "includeArchived": includeArchived])
        var items: [[String: Any]] = []
        var currentRunning: Set<String> = []
        var titleByKey: [String: String] = [:]

        var agyItems: [[String: Any]] = []
        if let convs = agyRes["conversations"] as? [[String: Any]] {
            for c in convs {
                let id = (c["id"] as? String) ?? ""
                let ann = (c["annotations"] as? [String: Any]) ?? [:]
                let st = (c["state"] as? [String: Any]) ?? [:]
                let meta = (c["metadata"] as? [String: Any]) ?? [:]
                let title = (ann["title"] as? String) ?? ""
                let summary = (st["summary"] as? String) ?? ""
                let runState = (st["runState"] as? String) ?? ""
                let updatedAt = (st["updateTime"] as? String) ?? (meta["createTime"] as? String) ?? ""
                let projectId = (meta["projectId"] as? String) ?? ""
                let groupId = (ann["conversationGroupId"] as? String) ?? ""
                let isRunning = (runState == "RUN_STATE_RUNNING" || runState == "RUN_STATE_CANCELLING")
                let key = "agy:" + id
                let finalTitle = title.isEmpty ? (summary.isEmpty ? "Session" : String(summary.prefix(36))) : title
                if isRunning { currentRunning.insert(key) }
                titleByKey[key] = finalTitle
                agyItems.append([
                    "key": key,
                    "id": id,
                    "source": "agy",
                    "title": finalTitle,
                    "summary": summary,
                    "projectId": projectId,
                    "projectName": agyMeta.names[projectId] ?? "",
                    "cwd": agyMeta.cwds[projectId] ?? "",
                    "groupId": groupId,
                    "updatedAt": updatedAt,
                    "running": isRunning,
                    "pinned": (ann["pinned"] as? Bool) ?? false,
                    "starred": (ann["starred"] as? Bool) ?? false,
                    "archived": (ann["archived"] as? Bool) ?? false
                ])
            }
            // Cache latest AGY sessions so restart moments never show blank
            if !includeArchived, let d = try? JSONSerialization.data(withJSONObject: agyItems) {
                try? d.write(to: agyCacheURL)
            }
        } else if let cachedData = try? Data(contentsOf: agyCacheURL),
                  let cached = try? JSONSerialization.jsonObject(with: cachedData) as? [[String: Any]] {
            agyItems = cached.map { item in
                var copy = item
                copy["running"] = false
                if let pid = copy["projectId"] as? String, let pn = agyMeta.names[pid], !pn.isEmpty {
                    copy["projectName"] = pn
                }
                if let pid = copy["projectId"] as? String, let cw = agyMeta.cwds[pid], !cw.isEmpty {
                    copy["cwd"] = cw
                }
                return copy
            }
        }
        items.append(contentsOf: agyItems)

        // Detect newly completed running tasks -> unread badge + macOS notification!
        let finished = prevRunningKeys.subtracting(currentRunning)
        for k in finished {
            unreadCompletedKeys.insert(k)
            if let t = titleByKey[k] {
                sendCompletionNotification(title: t)
            }
        }
        prevRunningKeys = currentRunning
        updateStatusBarBadge(runningCount: currentRunning.count, unreadCount: unreadCompletedKeys.count)

        items.append(contentsOf: loadCodexSessions())
        items.append(contentsOf: loadClaudeSessions())

        // Built-in extra agents (Pi, Orca, Muse, GrokBot) + user custom agents
        let extraBuiltins: [(String, String, String, String)] = [
            ("pi",      "Pi",       "~/.pi/agent/sessions", "Terminal"),
            ("orca",    "Orca",     "~/.orca/sessions",     "Orca"),
            ("muse",    "Muse",     "~/.muse/sessions",     "Muse"),
            ("grokbot", "Grok Bot", "~/.grok/sessions",     "Grok Bot")
        ]
        for (src, lbl, dir, appName) in extraBuiltins {
            items.append(contentsOf: loadGenericDirSessions(source: src, label: lbl, dirPath: dir, appName: appName))
        }

        let styles = readStyles()
        let prefs = (styles["__prefs__"] as? [String: Any]) ?? [:]
        if let customAgents = prefs["customAgents"] as? [[String: Any]] {
            for ca in customAgents {
                let src = (ca["id"] as? String) ?? "custom"
                let lbl = (ca["name"] as? String) ?? "Agent"
                let dir = (ca["path"] as? String) ?? ""
                let appName = (ca["appName"] as? String) ?? lbl
                if !dir.isEmpty {
                    items.append(contentsOf: loadGenericDirSessions(source: src, label: lbl, dirPath: dir, appName: appName))
                }
            }
        }

        items.sort { (($0["updatedAt"] as? String) ?? "") > (($1["updatedAt"] as? String) ?? "") }
        return [
            "sessions": items,
            "styles": styles,
            "prefs": prefs,
            "unreadKeys": Array(unreadCompletedKeys),
            "pinned": isPinned,
            "snapEdge": snapEdge.rawValue,
            "collapsed": isCollapsed,
            "bridgeStatus": checkBridgeStatus()
        ]
    }

    // MARK: - Opt-in Agent Quota / Usage Telemetry (100% local, read-only)
    func loadQuotaStats() -> [String: Any] {
        var result: [String: Any] = [:]
        let home = FileManager.default.homeDirectoryForCurrentUser
        let now = Date()
        let dayAgo = now.addingTimeInterval(-86400)

        // 1. Codex: exact rate_limits from latest local session jsonl + today's tokens from state_5.sqlite
        var codexUsedPct: Double? = nil
        var codexWeekPct: Double? = nil
        var codexResetAt: Int64 = 0
        var codexWindowMin: Int = 300
        var codexTodayTokens: Int64 = 0
        var codexTodaySessions: Int = 0

        let dbPath = latestCodexStateDBPath()
        var db: OpaquePointer?
        if sqlite3_open_v2(dbPath, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK, let db = db {
            defer { sqlite3_close(db) }
            let cutoff = Int64(dayAgo.timeIntervalSince1970)
            let sql = "SELECT COUNT(*), COALESCE(SUM(tokens_used), 0) FROM threads WHERE updated_at >= \(cutoff);"
            var stmt: OpaquePointer?
            if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt = stmt {
                defer { sqlite3_finalize(stmt) }
                if sqlite3_step(stmt) == SQLITE_ROW {
                    codexTodaySessions = Int(sqlite3_column_int(stmt, 0))
                    codexTodayTokens = sqlite3_column_int64(stmt, 1)
                }
            }
        }

        let nowEpoch = Int64(now.timeIntervalSince1970)
        var bestResetAt: Int64 = -1
        var codexWeekResetAt: Int64 = 0
        let codexSessionsDir = home.appendingPathComponent(".codex/sessions", isDirectory: true)
        if let enumerator = FileManager.default.enumerator(
            at: codexSessionsDir,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) {
            var recent: [(url: URL, mod: Date, path: String)] = []
            for case let u as URL in enumerator where u.pathExtension == "jsonl" {
                let m = (try? u.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                recent.append((u, m, u.path))
            }
            // Combine newest by mtime and newest by date-folder path so touched old files never shadow real recent sessions
            let byMod = recent.sorted { $0.mod > $1.mod }.prefix(10)
            let byPath = recent.sorted { $0.path > $1.path }.prefix(10)
            var seenPaths = Set<String>()
            var candidates: [URL] = []
            for item in Array(byMod) + Array(byPath) {
                if seenPaths.insert(item.path).inserted { candidates.append(item.url) }
            }
            for url in candidates {
                guard let fh = try? FileHandle(forReadingFrom: url) else { continue }
                defer { try? fh.close() }
                let size = (try? fh.seekToEnd()) ?? 0
                let readLen: UInt64 = min(size, 131072)
                if size > readLen { try? fh.seek(toOffset: size - readLen) } else { try? fh.seek(toOffset: 0) }
                guard let chunk = try? fh.read(upToCount: Int(readLen)),
                      let txt = String(data: chunk, encoding: .utf8) else { continue }
                for line in txt.split(separator: "\n").reversed() {
                    if !line.contains("\"rate_limits\"") { continue }
                    guard let d = line.data(using: .utf8),
                          let obj = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { continue }
                    let payload = (obj["payload"] as? [String: Any]) ?? obj
                    if let rl = payload["rate_limits"] as? [String: Any],
                       let pri = rl["primary"] as? [String: Any],
                       let pctNum = pri["used_percent"] as? NSNumber {
                        let ra = (pri["resets_at"] as? NSNumber)?.int64Value ?? 0
                        if ra > bestResetAt {
                            bestResetAt = ra
                            codexUsedPct = pctNum.doubleValue
                            if let wm = (pri["window_minutes"] as? NSNumber)?.intValue { codexWindowMin = wm }
                            codexResetAt = ra
                            if let sec = rl["secondary"] as? [String: Any], let wp = sec["used_percent"] as? NSNumber {
                                codexWeekPct = wp.doubleValue
                                codexWeekResetAt = (sec["resets_at"] as? NSNumber)?.int64Value ?? 0
                            }
                        }
                        break
                    }
                }
            }
        }
        // If a quota window's resets_at timestamp has already passed, its usage has reset to 0%!
        if codexResetAt > 0 && nowEpoch >= codexResetAt {
            codexUsedPct = 0.0
        }
        if codexWeekResetAt > 0 && nowEpoch >= codexWeekResetAt {
            codexWeekPct = 0.0
        }
        result["codex"] = [
            "name": "Codex",
            "usedPercent": codexUsedPct as Any,
            "weekPercent": codexWeekPct as Any,
            "windowMinutes": codexWindowMin,
            "resetsAt": codexResetAt,
            "todayTokens": codexTodayTokens,
            "todaySessions": codexTodaySessions
        ]

        // 2. Claude Code: scan recent 24h project jsonl files for real usage tokens
        var claudeTodayTokens: Int64 = 0
        var claudeTodaySessions: Int = 0
        let claudeDir = home.appendingPathComponent(".claude/projects", isDirectory: true)
        if let enumerator = FileManager.default.enumerator(
            at: claudeDir,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) {
            for case let u as URL in enumerator where u.pathExtension == "jsonl" {
                let m = (try? u.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                if m < dayAgo { continue }
                claudeTodaySessions += 1
                if let content = try? String(contentsOf: u, encoding: .utf8) {
                    for line in content.split(separator: "\n") {
                        if !line.contains("\"usage\"") { continue }
                        guard let d = line.data(using: .utf8),
                              let obj = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { continue }
                        let msg = (obj["message"] as? [String: Any]) ?? obj
                        if let uObj = msg["usage"] as? [String: Any] {
                            let inp = (uObj["input_tokens"] as? Int64) ?? Int64((uObj["input_tokens"] as? Int) ?? 0)
                            let outp = (uObj["output_tokens"] as? Int64) ?? Int64((uObj["output_tokens"] as? Int) ?? 0)
                            let cr = (uObj["cache_read_input_tokens"] as? NSNumber)?.int64Value ?? 0
                            let cc = (uObj["cache_creation_input_tokens"] as? NSNumber)?.int64Value ?? 0
                            claudeTodayTokens += (inp + outp + cr + cc)
                        }
                    }
                }
            }
        }
        result["claude"] = [
            "name": "Claude",
            "todayTokens": claudeTodayTokens,
            "todaySessions": claudeTodaySessions
        ]

        // 3. Antigravity: today's active & running sessions from cache
        var agyTodaySessions = 0
        var agyTotalSessions = 0
        if let cachedData = try? Data(contentsOf: agyCacheURL),
           let cached = try? JSONSerialization.jsonObject(with: cachedData) as? [[String: Any]] {
            agyTotalSessions = cached.count
            let iso = ISO8601DateFormatter()
            iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            let isoBasic = ISO8601DateFormatter()
            for item in cached {
                let ts = (item["updatedAt"] as? String) ?? ""
                if let dt = iso.date(from: ts) ?? isoBasic.date(from: ts), dt >= dayAgo {
                    agyTodaySessions += 1
                }
            }
        }
        result["agy"] = [
            "name": "Antigravity",
            "todaySessions": agyTodaySessions,
            "totalSessions": agyTotalSessions,
            "running": prevRunningKeys.count
        ]

        return ["quotas": result, "updatedAt": Int64(now.timeIntervalSince1970)]
    }
}
