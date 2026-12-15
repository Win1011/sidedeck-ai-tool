import Cocoa
import WebKit
import QuartzCore
import Darwin
import SQLite3

// Antigravity jump socket and bridge install. Moved unchanged from main.swift.
extension AppDelegate {
    func sendJumpSocket(path sockPath: String, conversationId: String) -> Bool {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        if fd < 0 { return false }
        defer { close(fd) }

        var tv = timeval(tv_sec: 0, tv_usec: 350_000)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))

        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let maxLen = MemoryLayout.size(ofValue: addr.sun_path)
        let bytes = Array(sockPath.utf8)
        guard bytes.count < maxLen else { return false }
        withUnsafeMutableBytes(of: &addr.sun_path) { raw in
            for i in 0..<bytes.count { raw[i] = bytes[i] }
            raw[bytes.count] = 0
        }

        let res = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                connect(fd, sa, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        if res != 0 { return false }

        let msg = "{\"id\":\"\(conversationId)\"}\n"
        _ = msg.withCString { cstr in send(fd, cstr, strlen(cstr), 0) }

        var buf = [UInt8](repeating: 0, count: 256)
        let n = recv(fd, &buf, buf.count, 0)
        if n > 0, let replyStr = String(bytes: buf[0..<n], encoding: .utf8) {
            return replyStr.contains("acked") || replyStr.contains("\"delivered\":1")
        }
        return false
    }

    func pingJumpSocket(path sockPath: String) -> String {
        guard FileManager.default.fileExists(atPath: sockPath) else { return "missing" }
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        if fd < 0 { return "missing" }
        defer { close(fd) }

        var tv = timeval(tv_sec: 0, tv_usec: 180_000)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))

        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let maxLen = MemoryLayout.size(ofValue: addr.sun_path)
        let bytes = Array(sockPath.utf8)
        guard bytes.count < maxLen else { return "missing" }
        withUnsafeMutableBytes(of: &addr.sun_path) { raw in
            for i in 0..<bytes.count { raw[i] = bytes[i] }
            raw[bytes.count] = 0
        }
        let res = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                connect(fd, sa, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        if res != 0 { return "offline" }

        let msg = "{\"ping\":true}\n"
        _ = msg.withCString { cstr in send(fd, cstr, strlen(cstr), 0) }
        var buf = [UInt8](repeating: 0, count: 256)
        let n = recv(fd, &buf, buf.count, 0)
        if n > 0, let replyStr = String(bytes: buf[0..<n], encoding: .utf8) {
            if replyStr.contains("\"status\":\"ready\"") { return "ready" }
            if replyStr.contains("no_client") { return "no_client" }
        }
        return "no_client"
    }

    func checkBridgeStatus() -> [String: Any] {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let pluginJson = "\(home)/.gemini/config/plugins/sidedeck-bridge/plugin.json"
        let installed = FileManager.default.fileExists(atPath: pluginJson)
        let agyInstalled = FileManager.default.fileExists(atPath: "/Applications/Antigravity.app")
        let sockStatus = pingJumpSocket(path: "\(home)/.config/sidedeck/jump.sock")
        let ready = (sockStatus == "ready")
        return [
            "agyInstalled": agyInstalled,
            "pluginInstalled": installed,
            "socketStatus": sockStatus,
            "ready": ready
        ]
    }

    func resolveNodeBinary() -> String? {
        let candidates = ["/opt/homebrew/bin/node", "/usr/local/bin/node", "/usr/bin/node"]
        for path in candidates where FileManager.default.isExecutableFile(atPath: path) {
            return path
        }
        return nil
    }

    func installBridgePlugin() -> Bool {
        guard let src = Bundle.main.resourceURL?.appendingPathComponent("sidedeck-bridge", isDirectory: true),
              FileManager.default.fileExists(atPath: src.path) else {
            return false
        }
        let destDir = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".gemini/config/plugins/sidedeck-bridge", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: destDir.deletingLastPathComponent(), withIntermediateDirectories: true)
            if FileManager.default.fileExists(atPath: destDir.path) {
                try FileManager.default.removeItem(at: destDir)
            }
            try FileManager.default.copyItem(at: src, to: destDir)
            try rewriteInstalledBridge(at: destDir)
            return true
        } catch {
            return false
        }
    }

    // The repo copies are portable. The installed copy gets this machine's node and socket.
    func rewriteInstalledBridge(at destDir: URL) throws {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let sock = "\(home)/.config/sidedeck/jump.sock"
        let node = resolveNodeBinary() ?? "node"
        let command = "\(node) \(destDir.appendingPathComponent("sync.mjs").path)"

        let hooksURL = destDir.appendingPathComponent("hooks.json")
        if let data = try? Data(contentsOf: hooksURL),
           var obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           var plugin = obj["sidedeck-bridge"] as? [String: Any] {
            for key in ["PreInvocation", "PostInvocation"] {
                guard var steps = plugin[key] as? [[String: Any]] else { continue }
                for i in steps.indices { steps[i]["command"] = command }
                plugin[key] = steps
            }
            obj["sidedeck-bridge"] = plugin
            let out = try JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted])
            try out.write(to: hooksURL)
        }

        let sideURL = destDir.appendingPathComponent("sidecar.json")
        if let data = try? Data(contentsOf: sideURL),
           var obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            var env = (obj["env"] as? [String: Any]) ?? [:]
            env["SIDEDECK_JUMP_SOCKET"] = sock
            obj["env"] = env
            if let nodePath = resolveNodeBinary() { obj["command"] = nodePath }
            let out = try JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted])
            try out.write(to: sideURL)
        }
    }

    func jumpToAntigravity(conversationId: String) -> Bool {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let sockets = [
            "\(home)/.config/sidedeck/jump.sock",
            "\(home)/.vibe-island/run/antigravity-jump.sock"
        ]
        var jumped = false
        for s in sockets {
            if FileManager.default.fileExists(atPath: s) {
                if sendJumpSocket(path: s, conversationId: conversationId) {
                    jumped = true
                    break
                }
            }
        }
        if !jumped, let deepURL = URL(string: "antigravity://conversation/\(conversationId)") {
            NSWorkspace.shared.open(deepURL)
        } else {
            let appURL = URL(fileURLWithPath: "/Applications/Antigravity.app")
            if FileManager.default.fileExists(atPath: appURL.path) {
                NSWorkspace.shared.openApplication(at: appURL, configuration: NSWorkspace.OpenConfiguration()) { _, _ in }
            }
        }
        return jumped
    }

}
