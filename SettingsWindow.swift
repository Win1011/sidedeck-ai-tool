import Cocoa
import WebKit
import QuartzCore
import Darwin
import SQLite3

// Settings window, wallpaper, and backup files. Moved unchanged from main.swift.
extension AppDelegate {
    func openSettingsWindow(tab: String? = nil) {
        let winW: CGFloat = 680
        let winH: CGFloat = 530
        let screen = panel.screen ?? NSScreen.main ?? NSScreen.screens.first
        let vf = screen?.visibleFrame ?? NSRect(x: 80, y: 80, width: 1280, height: 800)
        let rect = NSRect(
            x: vf.midX - winW / 2,
            y: vf.midY - winH / 2,
            width: winW,
            height: winH
        )

        if settingsWindow == nil {
            let sw = NSWindow(
                contentRect: rect,
                styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                backing: .buffered,
                defer: false
            )
            sw.title = "SideDeck 设置"
            sw.titleVisibility = .hidden
            sw.titlebarAppearsTransparent = true
            sw.isReleasedWhenClosed = false
            sw.minSize = NSSize(width: 580, height: 440)
            sw.isMovableByWindowBackground = true

            let box = NSView(frame: NSRect(origin: .zero, size: rect.size))
            box.autoresizingMask = [.width, .height]

            let blur = NSVisualEffectView(frame: box.bounds)
            blur.material = .sidebar
            blur.blendingMode = .behindWindow
            blur.state = .active
            blur.autoresizingMask = [.width, .height]
            box.addSubview(blur)

            let ucc = WKUserContentController()
            ucc.add(self, name: "settingsBridge")
            let cfg = WKWebViewConfiguration()
            cfg.userContentController = ucc

            let swv = DraggableWebView(frame: box.bounds, configuration: cfg)
            swv.autoresizingMask = [.width, .height]
            swv.setValue(false, forKey: "drawsBackground")
            box.addSubview(swv)

            sw.contentView = box
            settingsWindow = sw
            settingsWebView = swv

            if let url = Bundle.main.url(forResource: "settings", withExtension: "html") {
                swv.loadFileURL(url, allowingReadAccessTo: url.deletingLastPathComponent())
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) { [weak self] in
                self?.pushStateToSettings(tab: tab)
            }
        } else {
            pushStateToSettings(tab: tab)
        }

        settingsWindow?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func sendCompletionNotification(title: String) {
        let styles = readStyles()
        let prefs = (styles["__prefs__"] as? [String: Any]) ?? [:]
        if (prefs["notifyOnComplete"] as? Bool) == false { return }
        let safeTitle = title.replacingOccurrences(of: "\"", with: "'").replacingOccurrences(of: "\\", with: "")
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        proc.arguments = ["-e", "display notification \"\(safeTitle)\" with title \"SideDeck\" subtitle \"任务已完成\""]
        try? proc.run()
    }

    func pickCustomIconFile() {
        let openPanel = NSOpenPanel()
        openPanel.title = "选择自定义图标（PNG / SVG / JPG / GIF）"
        openPanel.canChooseFiles = true
        openPanel.canChooseDirectories = false
        openPanel.allowsMultipleSelection = false
        openPanel.allowedContentTypes = sidedeckContentTypes(["png", "svg", "jpg", "jpeg", "webp", "gif"])
        openPanel.begin { [weak self] response in
            guard let self = self, response == .OK, let url = openPanel.url,
                  let data = try? Data(contentsOf: url) else { return }
            let ext = url.pathExtension.lowercased()
            let mime = ext == "svg" ? "image/svg+xml" : (ext == "gif" ? "image/gif" : (ext == "jpg" || ext == "jpeg" ? "image/jpeg" : (ext == "webp" ? "image/webp" : "image/png")))
            let b64 = data.base64EncodedString()
            let dataUrl = "data:\(mime);base64,\(b64)"
            let iconId = "img_" + String(Int(Date().timeIntervalSince1970))
            let iconName = url.deletingPathExtension().lastPathComponent

            var styles = self.readStyles()
            var prefs = (styles["__prefs__"] as? [String: Any]) ?? [:]
            var customIcons = (prefs["customIcons"] as? [[String: Any]]) ?? []
            customIcons.append(["id": iconId, "name": iconName, "dataUrl": dataUrl])
            prefs["customIcons"] = customIcons
            styles["__prefs__"] = prefs
            self.writeStyles(styles)

            self.pushStateToSettings()
            if let d = try? JSONSerialization.data(withJSONObject: prefs),
               let s = String(data: d, encoding: .utf8) {
                self.webView.evaluateJavaScript("window.__applyExternalPrefs && window.__applyExternalPrefs(\(s));", completionHandler: nil)
            }
        }
    }

    func currentWallpaperDataUrl() -> String {
        let styles = readStyles()
        let prefs = (styles["__prefs__"] as? [String: Any]) ?? [:]
        guard let mime = prefs["wallpaperMime"] as? String, !mime.isEmpty,
              let data = try? Data(contentsOf: wallpaperURL), !data.isEmpty else {
            return ""
        }
        return "data:\(mime);base64,\(data.base64EncodedString())"
    }

    func pushWallpaperToWeb() {
        let dataUrl = currentWallpaperDataUrl()
        let js = "window.__setWallpaper && window.__setWallpaper(\(jsonStringLiteral(dataUrl)));"
        webView.evaluateJavaScript(js, completionHandler: nil)
        settingsWebView?.evaluateJavaScript(js, completionHandler: nil)
    }

    func pickWallpaperFile() {
        let openPanel = NSOpenPanel()
        openPanel.title = "选择侧边栏壁纸（支持 PNG / JPG / GIF 动图 / WebP）"
        openPanel.canChooseFiles = true
        openPanel.canChooseDirectories = false
        openPanel.allowsMultipleSelection = false
        openPanel.allowedContentTypes = sidedeckContentTypes(["png", "jpg", "jpeg", "gif", "webp"])
        openPanel.begin { [weak self] response in
            guard let self = self, response == .OK, let url = openPanel.url,
                  let data = try? Data(contentsOf: url) else { return }
            let ext = url.pathExtension.lowercased()
            let mime = ext == "gif" ? "image/gif" : (ext == "jpg" || ext == "jpeg" ? "image/jpeg" : (ext == "webp" ? "image/webp" : "image/png"))
            try? data.write(to: self.wallpaperURL)

            var styles = self.readStyles()
            var prefs = (styles["__prefs__"] as? [String: Any]) ?? [:]
            prefs["wallpaperMime"] = mime
            prefs["wallpaperName"] = url.lastPathComponent
            prefs["wallpaperEnabled"] = true
            if prefs["wallpaperOpacity"] == nil { prefs["wallpaperOpacity"] = 0.72 }
            if prefs["wallpaperBlur"] == nil { prefs["wallpaperBlur"] = 0 }
            if prefs["wallpaperFit"] == nil { prefs["wallpaperFit"] = "cover" }
            styles["__prefs__"] = prefs
            self.writeStyles(styles)

            self.pushWallpaperToWeb()
            self.pushStateToSettings()
            if let d = try? JSONSerialization.data(withJSONObject: prefs),
               let s = String(data: d, encoding: .utf8) {
                self.webView.evaluateJavaScript("window.__applyExternalPrefs && window.__applyExternalPrefs(\(s));", completionHandler: nil)
            }
        }
    }

    func clearWallpaper() {
        try? FileManager.default.removeItem(at: wallpaperURL)
        var styles = readStyles()
        var prefs = (styles["__prefs__"] as? [String: Any]) ?? [:]
        prefs["wallpaperEnabled"] = false
        prefs["wallpaperMime"] = ""
        prefs["wallpaperName"] = ""
        styles["__prefs__"] = prefs
        writeStyles(styles)
        pushWallpaperToWeb()
        pushStateToSettings()
        if let d = try? JSONSerialization.data(withJSONObject: prefs),
           let s = String(data: d, encoding: .utf8) {
            webView.evaluateJavaScript("window.__applyExternalPrefs && window.__applyExternalPrefs(\(s));", completionHandler: nil)
        }
    }

    func exportBackupFile() {
        let savePanel = NSSavePanel()
        savePanel.title = "导出 SideDeck 配置备份"
        savePanel.nameFieldStringValue = "SideDeck-Backup.sidedeck"
        savePanel.begin { [weak self] resp in
            guard let self = self, resp == .OK, let url = savePanel.url else { return }
            let styles = self.readStyles()
            if let data = try? JSONSerialization.data(withJSONObject: styles, options: [.prettyPrinted]) {
                try? data.write(to: url)
                self.webView.evaluateJavaScript("window.__toast && window.__toast('配置备份已导出');", completionHandler: nil)
            }
        }
    }

    func importBackupFile() {
        let openPanel = NSOpenPanel()
        openPanel.title = "导入 SideDeck 配置备份 (.sidedeck / .json)"
        openPanel.canChooseFiles = true
        openPanel.canChooseDirectories = false
        openPanel.allowsMultipleSelection = false
        openPanel.allowedContentTypes = sidedeckContentTypes(["sidedeck", "json"])
        openPanel.begin { [weak self] resp in
            guard let self = self, resp == .OK, let url = openPanel.url,
                  let data = try? Data(contentsOf: url),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }
            self.writeStyles(obj)
            self.applyBlurPref()
            self.updateVisibilityForFrontmostApp()
            self.pushStateToSettings()
            if let prefs = obj["__prefs__"] as? [String: Any],
               let d = try? JSONSerialization.data(withJSONObject: prefs),
               let s = String(data: d, encoding: .utf8) {
                self.webView.evaluateJavaScript("window.__applyExternalPrefs && window.__applyExternalPrefs(\(s)); window.__toast && window.__toast('配置已还原 ✓');", completionHandler: nil)
            }
        }
    }

    func pushStateToSettings(tab: String? = nil) {
        let styles = readStyles()
        var payload: [String: Any] = [
            "prefs": (styles["__prefs__"] as? [String: Any]) ?? [:],
            "pinned": isPinned,
            "snapEdge": snapEdge.rawValue,
            "launchAtLogin": isLaunchAtLoginEnabled(),
            "runningApps": listRunningAppNames(),
            "wallpaperDataUrl": currentWallpaperDataUrl()
        ]
        if let tab = tab, !tab.isEmpty { payload["tab"] = tab }
        if let d = try? JSONSerialization.data(withJSONObject: payload),
           let s = String(data: d, encoding: .utf8) {
            settingsWebView?.evaluateJavaScript("window.__initSettings && window.__initSettings(\(s));", completionHandler: nil)
        }
    }

}
