import Cocoa
import WebKit
import QuartzCore
import Darwin
import SQLite3

// App entry, panel lifecycle, and the webview message router.
// Window chrome, snapping, the bridge, settings, and session loading are in the other Swift files.
final class AppDelegate: NSObject, NSApplicationDelegate, WKScriptMessageHandler {
    var panel: FloatingPanel!
    var webView: DraggableWebView!
    var blurView: NSVisualEffectView!
    var settingsWindow: NSWindow?
    var settingsWebView: DraggableWebView?
    var statusItem: NSStatusItem?
    var rightResizeHandle: ResizeHandleView!
    var leftResizeHandle: ResizeHandleView!
    var dragBarView: DragBarView!
    var snapTimer: Timer?

    var isCollapsed = false
    var autoExpandedByHover = false
    var isPinned = true
    var snapEdge: SnapEdge = .leftOutside
    var isUserDragging = false
    var isUserResizing = false

    var expandedWidth: CGFloat = 248
    let collapsedWidth: CGFloat = 46
    var lastTargetRect: NSRect = .zero
    var lastActiveTargetApp: String? = nil
    var lastActiveTargetPid: pid_t = 0
    var prevRunningKeys: Set<String> = []
    var unreadCompletedKeys: Set<String> = []
    var activeIncludeArchived = false
    var sessionsLoadInFlight = false
    var launchedWithoutStyles = false
    var globalKeyMonitor: Any?

    var configDir: URL {
        let dir = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".config/sidedeck", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    var stylesURL: URL { configDir.appendingPathComponent("styles.json") }
    var configURL: URL { configDir.appendingPathComponent("config.json") }
    var agyCacheURL: URL { configDir.appendingPathComponent("agy-cache.json") }
    var wallpaperURL: URL { configDir.appendingPathComponent("wallpaper.dat") }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        launchedWithoutStyles = !FileManager.default.fileExists(atPath: stylesURL.path)
        loadWindowPrefs()

        let screen = NSScreen.main ?? NSScreen.screens.first
        let vf = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let initialFrame = NSRect(
            x: vf.minX + 8,
            y: vf.minY + 8,
            width: expandedWidth,
            height: vf.height - 16
        )

        panel = FloatingPanel(
            contentRect: initialFrame,
            styleMask: [.borderless, .fullSizeContentView, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.isMovableByWindowBackground = false

        let container = NSView(frame: NSRect(origin: .zero, size: initialFrame.size))
        container.wantsLayer = true
        container.layer?.cornerRadius = 16
        container.layer?.masksToBounds = true
        container.autoresizingMask = [.width, .height]

        let blur = NSVisualEffectView(frame: container.bounds)
        blur.material = .sidebar
        blur.blendingMode = .behindWindow
        blur.state = .active
        blur.autoresizingMask = [.width, .height]
        container.addSubview(blur)
        blurView = blur
        applyBlurPref()

        let contentController = WKUserContentController()
        contentController.add(self, name: "bridge")

        let webConfig = WKWebViewConfiguration()
        webConfig.userContentController = contentController

        webView = DraggableWebView(frame: container.bounds, configuration: webConfig)
        webView.autoresizingMask = [.width, .height]
        webView.setValue(false, forKey: "drawsBackground")
        webView.enableExternalDrops()
        webView.onExternalDragState = { [weak self] active in
            self?.webView.evaluateJavaScript("window.__setExternalDragOver && window.__setExternalDragOver(\(active ? "true" : "false"));", completionHandler: nil)
        }
        webView.onExternalDropFiles = { [weak self] urls in
            self?.handleExternalDroppedFiles(urls)
        }
        webView.onExternalDropText = { [weak self] text in
            guard let self = self else { return }
            self.webView.evaluateJavaScript("window.__onExternalDropText && window.__onExternalDropText(\(self.jsonStringLiteral(text)));", completionHandler: nil)
        }
        container.addSubview(webView)

        // Right-edge resize handle
        rightResizeHandle = ResizeHandleView(frame: NSRect(
            x: container.bounds.width - 6, y: 0, width: 6, height: container.bounds.height
        ))
        rightResizeHandle.isLeftEdge = false
        rightResizeHandle.autoresizingMask = [.minXMargin, .height]
        rightResizeHandle.onDragStart = { [weak self] in self?.isUserResizing = true }
        rightResizeHandle.onDragDelta = { [weak self] dx in
            guard let self = self, !self.isCollapsed else { return }
            var f = self.panel.frame
            let newW = min(max(f.width + dx, 184), 400)
            f.size.width = newW
            self.expandedWidth = newW
            self.panel.setFrame(f, display: true, animate: false)
        }
        rightResizeHandle.onDragEnd = { [weak self] in
            self?.isUserResizing = false
            self?.saveWindowPrefs()
        }
        container.addSubview(rightResizeHandle)

        // Left-edge resize handle (useful when docked on the right side!)
        leftResizeHandle = ResizeHandleView(frame: NSRect(
            x: 0, y: 0, width: 6, height: container.bounds.height
        ))
        leftResizeHandle.isLeftEdge = true
        leftResizeHandle.autoresizingMask = [.maxXMargin, .height]
        leftResizeHandle.onDragStart = { [weak self] in self?.isUserResizing = true }
        leftResizeHandle.onDragDelta = { [weak self] dx in
            guard let self = self, !self.isCollapsed else { return }
            var f = self.panel.frame
            let newW = min(max(f.width - dx, 184), 400)
            let actualDelta = f.width - newW
            f.origin.x += actualDelta
            f.size.width = newW
            self.expandedWidth = newW
            self.panel.setFrame(f, display: true, animate: false)
        }
        leftResizeHandle.onDragEnd = { [weak self] in
            self?.isUserResizing = false
            self?.saveWindowPrefs()
        }
        container.addSubview(leftResizeHandle)

        // Native top drag bar sitting ABOVE webView (between traffic lights and right buttons)
        dragBarView = DragBarView(frame: NSRect(
            x: 44,
            y: container.bounds.height - 34,
            width: max(40, container.bounds.width - 134),
            height: 34
        ))
        dragBarView.autoresizingMask = [.width, .minYMargin]
        dragBarView.onDragStart = { [weak self] in
            self?.isUserDragging = true
        }
        dragBarView.onDragMove = { [weak self] dx, dy in
            guard let self = self else { return }
            var f = self.panel.frame
            f.origin.x += dx
            f.origin.y += dy
            self.panel.setFrame(f, display: true, animate: false)
        }
        dragBarView.onDragEnd = { [weak self] in
            guard let self = self else { return }
            self.isUserDragging = false
            self.evaluateSmartSnapAfterDrag()
            self.notifySnapStateToWeb()
        }
        dragBarView.onDoubleClick = { [weak self] in
            guard let self = self else { return }
            self.isPinned = true
            self.saveWindowPrefs()
            self.snapToTargetWindow(animated: true, force: true)
            self.notifySnapStateToWeb()
        }
        container.addSubview(dragBarView)

        panel.contentView = container
        snapToTargetWindow(animated: false, force: true)
        panel.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)

        if let htmlURL = Bundle.main.url(forResource: "index", withExtension: "html") {
            webView.loadFileURL(htmlURL, allowingReadAccessTo: htmlURL.deletingLastPathComponent())
        } else {
            let alert = NSAlert()
            alert.messageText = "SideDeck 找不到界面文件"
            alert.informativeText = "应用包里没有 index.html。请用仓库里的 build.sh 重新打包，不要只拷贝二进制。"
            alert.alertStyle = .warning
            alert.runModal()
        }

        setupStatusBarMenu()
        setupHotkeys()
        noteAccessibilityIfNeeded()

        // Observe frontmost app changes: ONLY show when Antigravity, Codex, or SideDeck is active
        NSWorkspace.shared.notificationCenter.addObserver(
            self,
            selector: #selector(handleActiveAppChanged(_:)),
            name: NSWorkspace.didActivateApplicationNotification,
            object: nil
        )

        // Smooth 25fps follow timer (zero-cost no-op when target window hasn't moved/resized)
        snapTimer = Timer.scheduledTimer(withTimeInterval: 0.04, repeats: true) { [weak self] _ in
            guard let self = self else { return }
            self.updateVisibilityForFrontmostApp()
            self.checkEdgeHoverReveal()
            guard self.panel.isVisible, self.isPinned, !self.isUserDragging, !self.isUserResizing else { return }
            self.snapToTargetWindow(animated: false, force: false)
        }
    }

    var launchAgentURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/LaunchAgents/local.sidedeck.plist")
    }

    func isLaunchAtLoginEnabled() -> Bool {
        FileManager.default.fileExists(atPath: launchAgentURL.path)
    }

    func setLaunchAtLogin(_ enabled: Bool) {
        if enabled {
            let appPath = FileManager.default.fileExists(atPath: "/Applications/SideDeck.app")
                ? "/Applications/SideDeck.app"
                : Bundle.main.bundlePath
            let plist = """
            <?xml version="1.0" encoding="UTF-8"?>
            <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
            <plist version="1.0">
            <dict>
              <key>Label</key>
              <string>local.sidedeck</string>
              <key>ProgramArguments</key>
              <array>
                <string>/usr/bin/open</string>
                <string>\(appPath)</string>
              </array>
              <key>RunAtLoad</key>
              <true/>
            </dict>
            </plist>
            """
            try? FileManager.default.createDirectory(at: launchAgentURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? plist.write(to: launchAgentURL, atomically: true, encoding: .utf8)
        } else {
            try? FileManager.default.removeItem(at: launchAgentURL)
        }
    }

    func setupStatusBarMenu() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let btn = item.button {
            if let img = NSImage(systemSymbolName: "sidebar.left", accessibilityDescription: "SideDeck") {
                img.isTemplate = true
                btn.image = img
            } else {
                btn.title = "❖"
            }
            btn.toolTip = "SideDeck"
        }
        let menu = NSMenu()
        menu.addItem(NSMenuItem(title: "显示 / 隐藏侧边栏", action: #selector(menuToggleVisible), keyEquivalent: ""))
        menu.addItem(NSMenuItem(title: "展开 / 收起为图标条 (⌥⌘S)", action: #selector(menuToggleCollapse), keyEquivalent: ""))
        menu.addItem(NSMenuItem(title: "快速搜索会话 (⌥⌘K)", action: #selector(menuFocusSearch), keyEquivalent: ""))
        menu.addItem(NSMenuItem(title: "全局命令面板 (⌥⌘P)", action: #selector(menuCmdPalette), keyEquivalent: ""))
        menu.addItem(NSMenuItem(title: "一键置顶当前会话 (⌥⌘D)", action: #selector(menuQuickPin), keyEquivalent: ""))
        menu.addItem(NSMenuItem.separator())
        menu.addItem(NSMenuItem(title: "偏好设置与调色…", action: #selector(menuOpenSettings), keyEquivalent: ","))
        menu.addItem(NSMenuItem(title: "辅助功能设置…", action: #selector(menuOpenAccessibility), keyEquivalent: ""))
        menu.addItem(NSMenuItem(title: "重播 Hello 启动动画", action: #selector(menuReplayHello), keyEquivalent: ""))
        menu.addItem(NSMenuItem.separator())
        menu.addItem(NSMenuItem(title: "退出 SideDeck", action: #selector(menuQuit), keyEquivalent: "q"))
        for m in menu.items { m.target = self }
        item.menu = menu
        statusItem = item
    }

    @objc func menuToggleVisible() {
        if panel.isVisible { panel.orderOut(nil) }
        else { panel.makeKeyAndOrderFront(nil); NSApp.activate(ignoringOtherApps: true) }
    }

    @objc func menuToggleCollapse() {
        isCollapsed.toggle()
        if isPinned { snapToTargetWindow(animated: true, force: true) }
        else {
            var f = panel.frame
            let newW = isCollapsed ? collapsedWidth : expandedWidth
            if snapEdge == .rightInside || snapEdge == .rightOutside { f.origin.x += (f.width - newW) }
            f.size.width = newW
            animatePanel(to: f, duration: 0.18)
        }
        webView.evaluateJavaScript("window.__setCollapsed && window.__setCollapsed(\(isCollapsed ? "true" : "false"));", completionHandler: nil)
    }

    @objc func menuFocusSearch() {
        if isCollapsed { menuToggleCollapse() }
        panel.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        webView.evaluateJavaScript("window.__focusSearch && window.__focusSearch();", completionHandler: nil)
    }

    @objc func menuCmdPalette() {
        if isCollapsed { menuToggleCollapse() }
        panel.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        webView.evaluateJavaScript("window.__openCmdPalette && window.__openCmdPalette();", completionHandler: nil)
    }

    @objc func menuQuickPin() {
        panel.orderFront(nil)
        webView.evaluateJavaScript("window.__quickPinCurrent && window.__quickPinCurrent();", completionHandler: nil)
    }

    func handleExternalDroppedFiles(_ urls: [URL]) {
        guard let url = urls.first else { return }
        var isDir: ObjCBool = false
        if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue {
            let name = url.lastPathComponent
            var styles = readStyles()
            var prefs = (styles["__prefs__"] as? [String: Any]) ?? [:]
            var projects = (prefs["projects"] as? [[String: Any]]) ?? []
            let colors = ["#6366f1","#ec4899","#0ea5e9","#10b981","#f59e0b","#a855f7"]
            projects.append([
                "id": "p_" + String(Int(Date().timeIntervalSince1970)),
                "name": name,
                "icon": "so:folder-bold-duotone",
                "color": colors[projects.count % colors.count],
                "cwd": url.path
            ])
            prefs["projects"] = projects
            styles["__prefs__"] = prefs
            writeStyles(styles)
            if let d = try? JSONSerialization.data(withJSONObject: prefs),
               let s = String(data: d, encoding: .utf8) {
                webView.evaluateJavaScript("window.__applyExternalPrefs && window.__applyExternalPrefs(\(s)); window.__toast && window.__toast(\(jsonStringLiteral("已导入项目文件夹 · " + name)));", completionHandler: nil)
            }
            pushStateToSettings()
            return
        }

        let ext = url.pathExtension.lowercased()
        if ["png", "jpg", "jpeg", "gif", "webp"].contains(ext), let data = try? Data(contentsOf: url) {
            let mime = ext == "gif" ? "image/gif" : (ext == "jpg" || ext == "jpeg" ? "image/jpeg" : (ext == "webp" ? "image/webp" : "image/png"))
            try? data.write(to: wallpaperURL)
            var styles = readStyles()
            var prefs = (styles["__prefs__"] as? [String: Any]) ?? [:]
            prefs["wallpaperMime"] = mime
            prefs["wallpaperName"] = url.lastPathComponent
            prefs["wallpaperEnabled"] = true
            if prefs["wallpaperOpacity"] == nil { prefs["wallpaperOpacity"] = 0.72 }
            styles["__prefs__"] = prefs
            writeStyles(styles)
            pushWallpaperToWeb()
            pushStateToSettings()
            if let d = try? JSONSerialization.data(withJSONObject: prefs),
               let s = String(data: d, encoding: .utf8) {
                webView.evaluateJavaScript("window.__applyExternalPrefs && window.__applyExternalPrefs(\(s)); window.__toast && window.__toast(\(jsonStringLiteral("已设为壁纸 · " + url.lastPathComponent)));", completionHandler: nil)
            }
        }
    }

    func updateStatusBarBadge(runningCount: Int, unreadCount: Int) {
        DispatchQueue.main.async { [weak self] in
            guard let btn = self?.statusItem?.button else { return }
            if runningCount > 0 {
                btn.title = " \(runningCount)"
                btn.toolTip = "SideDeck · \(runningCount) 个任务运行中"
            } else if unreadCount > 0 {
                btn.title = " •\(unreadCount)"
                btn.toolTip = "SideDeck · \(unreadCount) 个任务刚完成"
            } else {
                btn.title = ""
                btn.toolTip = "SideDeck"
            }
        }
    }

    @objc func menuOpenSettings() { openSettingsWindow() }

    @objc func menuOpenAccessibility() {
        let candidates = [
            "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_Accessibility",
            "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"
        ]
        for item in candidates {
            if let url = URL(string: item), NSWorkspace.shared.open(url) { return }
        }
    }

    func noteAccessibilityIfNeeded() {
        guard globalKeyMonitor == nil else { return }
        let key = "sidedeck.didExplainAccessibility"
        if UserDefaults.standard.bool(forKey: key) { return }
        UserDefaults.standard.set(true, forKey: key)
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.4) { [weak self] in
            self?.webView.evaluateJavaScript(
                "window.__toast && window.__toast('全局快捷键需要辅助功能权限。可从菜单栏 SideDeck 打开系统设置。');",
                completionHandler: nil
            )
        }
    }

    func explainFollowIfNeeded() {
        guard launchedWithoutStyles else { return }
        let key = "sidedeck.didExplainFollow"
        if UserDefaults.standard.bool(forKey: key) { return }
        UserDefaults.standard.set(true, forKey: key)
        statusItem?.button?.toolTip = "SideDeck。侧边栏在 Antigravity、Codex 或 Claude 位于前台时出现。"
        postNotice("侧边栏会在 Antigravity、Codex 或 Claude 位于前台时出现。也可以从菜单栏的 SideDeck 图标打开。")
    }

    func postNotice(_ message: String) {
        let safe = message.replacingOccurrences(of: "\"", with: "'").replacingOccurrences(of: "\\", with: "")
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        proc.arguments = ["-e", "display notification \"\(safe)\" with title \"SideDeck\""]
        try? proc.run()
    }
    @objc func menuReplayHello() {
        panel.makeKeyAndOrderFront(nil)
        webView.evaluateJavaScript("window.__replaySplash && window.__replaySplash();", completionHandler: nil)
    }
    @objc func menuQuit() { NSApp.terminate(nil) }

    func checkEdgeHoverReveal() {
        let styles = readStyles()
        let prefs = (styles["__prefs__"] as? [String: Any]) ?? [:]
        guard (prefs["edgeHoverReveal"] as? Bool) == true else {
            autoExpandedByHover = false
            return
        }
        guard panel.isVisible, !isUserDragging, !isUserResizing else { return }
        let mouse = NSEvent.mouseLocation
        guard let screen = panel.screen ?? NSScreen.main ?? NSScreen.screens.first else { return }
        let vf = screen.visibleFrame
        let isRight = (snapEdge == .rightInside || snapEdge == .rightOutside)

        if isCollapsed {
            let nearEdge = isRight ? (mouse.x >= vf.maxX - 6) : (mouse.x <= vf.minX + 6)
            if nearEdge && mouse.y >= vf.minY && mouse.y <= vf.maxY {
                autoExpandedByHover = true
                menuToggleCollapse()
            }
        } else if autoExpandedByHover {
            let expandedRect = panel.frame.insetBy(dx: -20, dy: -16)
            if !expandedRect.contains(mouse) {
                autoExpandedByHover = false
                menuToggleCollapse()
            }
        }
    }

    func setupHotkeys() {
        let handler: (NSEvent) -> Void = { [weak self] ev in
            guard let self = self else { return }
            let flags = ev.modifierFlags.intersection(.deviceIndependentFlagsMask)
            if flags == [.command, .option] {
                let ch = ev.charactersIgnoringModifiers?.lowercased() ?? ""
                if ch == "s" {
                    DispatchQueue.main.async { self.autoExpandedByHover = false; self.menuToggleCollapse() }
                } else if ch == "k" {
                    DispatchQueue.main.async { self.menuFocusSearch() }
                } else if ch == "p" {
                    DispatchQueue.main.async { self.menuCmdPalette() }
                } else if ch == "d" {
                    DispatchQueue.main.async { self.menuQuickPin() }
                } else if let d = Int(ch), d >= 1 && d <= 8 {
                    DispatchQueue.main.async {
                        self.webView.evaluateJavaScript("window.__triggerQuickTile && window.__triggerQuickTile(\(d - 1));", completionHandler: nil)
                    }
                }
            }
        }
        globalKeyMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown, handler: handler)
        NSEvent.addLocalMonitorForEvents(matching: .keyDown) { ev in
            handler(ev)
            return ev
        }
    }

    @objc func handleActiveAppChanged(_ note: Notification) {
        updateVisibilityForFrontmostApp()
        if panel.isVisible && isPinned && !isUserDragging && !isUserResizing {
            snapToTargetWindow(animated: false, force: true)
        }
    }

    func followMode() -> String {
        let styles = readStyles()
        let prefs = (styles["__prefs__"] as? [String: Any]) ?? [:]
        return (prefs["followMode"] as? String) ?? "selected"
    }

    func enabledFollowApps() -> [String] {
        let styles = readStyles()
        let prefs = (styles["__prefs__"] as? [String: Any]) ?? [:]
        if let arr = prefs["followApps"] as? [String], !arr.isEmpty {
            return arr
        }
        return ["Antigravity", "Codex", "Claude", "Orca", "Muse", "Grok Bot"]
    }

    func activeTargetAppName() -> String? {
        guard let front = NSWorkspace.shared.frontmostApplication else { return nil }
        if front.processIdentifier == ProcessInfo.processInfo.processIdentifier { return "__self__" }
        let name = front.localizedName ?? ""
        if followMode() == "all" {
            if !name.isEmpty {
                lastActiveTargetApp = name
                lastActiveTargetPid = front.processIdentifier
            }
            return name.isEmpty ? "__any__" : name
        }
        let bundleId = (front.bundleIdentifier ?? "").lowercased()
        let allowed = enabledFollowApps()
        for app in allowed {
            if name.caseInsensitiveCompare(app) == .orderedSame ||
               bundleId.contains(app.lowercased().replacingOccurrences(of: " ", with: "")) {
                lastActiveTargetApp = name.isEmpty ? app : name
                lastActiveTargetPid = front.processIdentifier
                return name.isEmpty ? app : name
            }
        }
        return nil
    }

    func listRunningAppNames() -> [String] {
        let myPid = ProcessInfo.processInfo.processIdentifier
        var seen = Set<String>()
        var names: [String] = []
        for app in NSWorkspace.shared.runningApplications {
            if app.activationPolicy != .regular { continue }
            if app.processIdentifier == myPid { continue }
            if let n = app.localizedName, !n.isEmpty, !seen.contains(n) {
                seen.insert(n)
                names.append(n)
            }
        }
        return names.sorted()
    }

    func updateVisibilityForFrontmostApp() {
        if activeTargetAppName() != nil {
            if !panel.isVisible {
                panel.orderFront(nil)
            }
        } else {
            if panel.isVisible {
                panel.orderOut(nil)
                explainFollowIfNeeded()
            }
            if let sw = settingsWindow, sw.isVisible {
                sw.orderOut(nil)
            }
        }
    }

    func loadWindowPrefs() {
        let styles = readStyles()
        if let prefs = styles["__window__"] as? [String: Any] {
            if let w = prefs["width"] as? Double, w >= 184 && w <= 400 {
                expandedWidth = CGFloat(w)
            }
            if let edgeStr = prefs["snapEdge"] as? String, let edge = SnapEdge(rawValue: edgeStr) {
                snapEdge = edge
            }
            if let pinned = prefs["pinned"] as? Bool {
                isPinned = pinned
            }
        }
    }

    func saveWindowPrefs() {
        var styles = readStyles()
        styles["__window__"] = [
            "width": Double(expandedWidth),
            "snapEdge": snapEdge.rawValue,
            "pinned": isPinned
        ]
        writeStyles(styles)
    }

    func applyBlurPref() {
        let styles = readStyles()
        let prefs = (styles["__prefs__"] as? [String: Any]) ?? [:]
        let frosted = (prefs["frosted"] as? Bool) ?? true
        blurView?.isHidden = !frosted
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let body = message.body as? [String: Any],
              let action = body["action"] as? String else { return }

        if message.name == "settingsBridge" {
            switch action {
            case "updatePrefs":
                if let patch = body["patch"] as? [String: Any] {
                    var styles = readStyles()
                    var prefs = (styles["__prefs__"] as? [String: Any]) ?? [:]
                    for (k, v) in patch { prefs[k] = v }
                    styles["__prefs__"] = prefs
                    writeStyles(styles)
                    applyBlurPref()
                    updateVisibilityForFrontmostApp()
                    if let d = try? JSONSerialization.data(withJSONObject: prefs),
                       let s = String(data: d, encoding: .utf8) {
                        webView.evaluateJavaScript("window.__applyExternalPrefs && window.__applyExternalPrefs(\(s));", completionHandler: nil)
                    }
                }
            case "setPinMode":
                if let edgeStr = body["edge"] as? String, let edge = SnapEdge(rawValue: edgeStr) {
                    snapEdge = edge
                    isPinned = true
                    saveWindowPrefs()
                    snapToTargetWindow(animated: true, force: true)
                    notifySnapStateToWeb()
                } else if let pinned = body["pinned"] as? Bool {
                    isPinned = pinned
                    saveWindowPrefs()
                    if isPinned { snapToTargetWindow(animated: true, force: true) }
                    notifySnapStateToWeb()
                }
            case "setLaunchAtLogin":
                if let enabled = body["enabled"] as? Bool {
                    setLaunchAtLogin(enabled)
                }
            case "replayHello":
                menuReplayHello()
            case "pickCustomIcon":
                DispatchQueue.main.async { self.pickCustomIconFile() }
            case "pickWallpaper":
                DispatchQueue.main.async { self.pickWallpaperFile() }
            case "clearWallpaper":
                DispatchQueue.main.async { self.clearWallpaper() }
            case "refreshRunningApps":
                DispatchQueue.main.async { self.pushStateToSettings() }
            case "exportBackup":
                DispatchQueue.main.async { self.exportBackupFile() }
            case "importBackup":
                DispatchQueue.main.async { self.importBackupFile() }
            case "closeSettings":
                settingsWindow?.orderOut(nil)
            default:
                break
            }
            return
        }

        let reqId = body["reqId"] as? String

        switch action {
        case "loadSessions":
            let incArch = (body["includeArchived"] as? Bool) ?? activeIncludeArchived
            activeIncludeArchived = incArch
            if sessionsLoadInFlight {
                reply(reqId: reqId, data: ["pending": true])
                break
            }
            sessionsLoadInFlight = true
            Task {
                let payload = await self.loadAllSessions(includeArchived: incArch)
                await MainActor.run {
                    self.sessionsLoadInFlight = false
                    self.reply(reqId: reqId, data: payload)
                }
            }

        case "jumpSession":
            let id = (body["id"] as? String) ?? ""
            let source = (body["source"] as? String) ?? "agy"
            let key = "\(source):\(id)"
            unreadCompletedKeys.remove(key)
            updateStatusBarBadge(runningCount: prevRunningKeys.count, unreadCount: unreadCompletedKeys.count)
            if source == "agy" {
                let ok = jumpToAntigravity(conversationId: id)
                reply(reqId: reqId, data: ["ok": ok, "source": "agy"])
            } else if source == "codex" {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(id, forType: .string)
                var opened = false
                if !id.isEmpty, let deepURL = URL(string: "codex://threads/\(id)") {
                    opened = NSWorkspace.shared.open(deepURL)
                }
                if !opened {
                    if let codexURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.openai.codex") {
                        NSWorkspace.shared.openApplication(at: codexURL, configuration: NSWorkspace.OpenConfiguration()) { _, _ in }
                    } else if FileManager.default.fileExists(atPath: "/Applications/ChatGPT.app") {
                        NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: "/Applications/ChatGPT.app"), configuration: NSWorkspace.OpenConfiguration()) { _, _ in }
                    } else if FileManager.default.fileExists(atPath: "/Applications/Codex.app") {
                        NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: "/Applications/Codex.app"), configuration: NSWorkspace.OpenConfiguration()) { _, _ in }
                    }
                }
                reply(reqId: reqId, data: ["ok": true, "source": "codex", "app": "Codex"])
            } else {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(id, forType: .string)
                let appNameMap: [String: String] = [
                    "codex": "Codex",
                    "claude": "Claude",
                    "orca": "Orca",
                    "muse": "Muse",
                    "grokbot": "Grok Bot",
                    "pi": "Terminal"
                ]
                let customApp = (body["appName"] as? String) ?? appNameMap[source] ?? "Codex"
                let appURL = URL(fileURLWithPath: "/Applications/\(customApp).app")
                if FileManager.default.fileExists(atPath: appURL.path) {
                    NSWorkspace.shared.openApplication(at: appURL, configuration: NSWorkspace.OpenConfiguration()) { _, _ in }
                }
                reply(reqId: reqId, data: ["ok": true, "source": source, "app": customApp])
            }

        case "clearUnread":
            if let k = body["key"] as? String { unreadCompletedKeys.remove(k) }
            else { unreadCompletedKeys.removeAll() }
            reply(reqId: reqId, data: ["ok": true])

        case "archiveSession":
            let id = (body["id"] as? String) ?? ""
            let source = (body["source"] as? String) ?? "agy"
            let archived = (body["archived"] as? Bool) ?? true
            if source == "agy" {
                Task {
                    let res = await self.callAntigravity(method: "UpdateConversation", body: [
                        "conversationId": id,
                        "annotations": ["archived": archived]
                    ])
                    await MainActor.run { self.reply(reqId: reqId, data: res) }
                }
            } else {
                var styles = readStyles()
                let key = "\(source):\(id)"
                var entry = (styles[key] as? [String: Any]) ?? [:]
                entry["localArchived"] = archived
                styles[key] = entry
                writeStyles(styles)
                reply(reqId: reqId, data: ["ok": true, "styles": styles])
            }

        case "updateAntigravity":
            guard let id = body["conversationId"] as? String,
                  let annotations = body["annotations"] as? [String: Any] else { return }
            Task {
                let res = await self.callAntigravity(method: "UpdateConversation", body: [
                    "conversationId": id,
                    "annotations": annotations
                ])
                await MainActor.run { self.reply(reqId: reqId, data: res) }
            }

        case "createAntigravity":
            var payload: [String: Any] = [:]
            if let title = body["title"] as? String, !title.isEmpty { payload["title"] = title }
            if let prompt = body["prompt"] as? String, !prompt.isEmpty {
                payload["prompt"] = [["text": prompt]]
            }
            let icon = body["icon"] as? String
            let pinned = (body["pinned"] as? Bool) ?? true
            Task {
                let res = await self.callAntigravity(method: "CreateConversation", body: payload)
                if let conv = res["conversation"] as? [String: Any], let id = conv["id"] as? String {
                    if pinned {
                        _ = await self.callAntigravity(method: "UpdateConversation", body: [
                            "conversationId": id,
                            "annotations": ["pinned": true]
                        ])
                    }
                    if let icon = icon {
                        var styles = self.readStyles()
                        var entry = (styles["agy:" + id] as? [String: Any]) ?? [:]
                        entry["icon"] = icon
                        styles["agy:" + id] = entry
                        self.writeStyles(styles)
                    }
                    _ = await MainActor.run { self.jumpToAntigravity(conversationId: id) }
                }
                await MainActor.run { self.reply(reqId: reqId, data: res) }
            }

        case "saveStyle":
            guard let key = body["key"] as? String else { return }
            var styles = readStyles()
            var entry = (styles[key] as? [String: Any]) ?? [:]
            if let icon = body["icon"] as? String {
                if icon.isEmpty { entry.removeValue(forKey: "icon") }
                else { entry["icon"] = icon }
            }
            if let localStarred = body["localStarred"] as? Bool { entry["localStarred"] = localStarred }
            if let localPinned = body["localPinned"] as? Bool { entry["localPinned"] = localPinned }
            if let customTitle = body["customTitle"] as? String { entry["customTitle"] = customTitle }
            if let category = body["category"] as? String { entry["category"] = category }
            if let statusTag = body["statusTag"] as? String {
                if statusTag.isEmpty { entry.removeValue(forKey: "statusTag") }
                else { entry["statusTag"] = statusTag }
            }
            styles[key] = entry
            writeStyles(styles)
            reply(reqId: reqId, data: ["ok": true, "styles": styles])

        case "savePrefs":
            var styles = readStyles()
            var prefs = (styles["__prefs__"] as? [String: Any]) ?? [:]
            for (k, v) in body where k != "action" && k != "reqId" {
                prefs[k] = v
            }
            styles["__prefs__"] = prefs
            writeStyles(styles)
            reply(reqId: reqId, data: ["ok": true, "prefs": prefs])

        case "toggleCollapse":
            isCollapsed.toggle()
            if isPinned {
                snapToTargetWindow(animated: true, force: true)
            } else {
                var f = panel.frame
                let newW = isCollapsed ? collapsedWidth : expandedWidth
                if snapEdge == .rightInside || snapEdge == .rightOutside {
                    f.origin.x += (f.width - newW)
                }
                f.size.width = newW
                animatePanel(to: f, duration: 0.18)
            }
            reply(reqId: reqId, data: ["collapsed": isCollapsed])

        case "setPinMode":
            if let edgeStr = body["edge"] as? String, let edge = SnapEdge(rawValue: edgeStr) {
                snapEdge = edge
                isPinned = true
                saveWindowPrefs()
                snapToTargetWindow(animated: true, force: true)
            } else if let pinned = body["pinned"] as? Bool {
                isPinned = pinned
                saveWindowPrefs()
                if isPinned { snapToTargetWindow(animated: true, force: true) }
            } else {
                isPinned.toggle()
                saveWindowPrefs()
                if isPinned { snapToTargetWindow(animated: true, force: true) }
            }
            reply(reqId: reqId, data: ["pinned": isPinned, "snapEdge": snapEdge.rawValue])

        case "dragWindow":
            isUserDragging = true
            if let event = NSApp.currentEvent {
                panel.performDrag(with: event)
            }
            isUserDragging = false
            evaluateSmartSnapAfterDrag()
            reply(reqId: reqId, data: ["pinned": isPinned, "snapEdge": snapEdge.rawValue])

        case "openExternal":
            if let urlStr = body["url"] as? String, let url = URL(string: urlStr) {
                NSWorkspace.shared.open(url)
            }
            reply(reqId: reqId, data: ["ok": true])

        case "copyText":
            if let txt = body["text"] as? String {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(txt, forType: .string)
            }
            reply(reqId: reqId, data: ["ok": true])

        case "loadWallpaper":
            reply(reqId: reqId, data: ["dataUrl": currentWallpaperDataUrl()])

        case "loadQuotas":
            Task {
                let q = self.loadQuotaStats()
                await MainActor.run { self.reply(reqId: reqId, data: q) }
            }

        case "openFolder":
            if let p = body["path"] as? String, !p.isEmpty {
                let expanded = (p as NSString).expandingTildeInPath
                NSWorkspace.shared.open(URL(fileURLWithPath: expanded))
            }
            reply(reqId: reqId, data: ["ok": true])

        case "resumeInTerminal":
            let source = (body["source"] as? String) ?? ""
            let id = (body["id"] as? String) ?? ""
            let cwd = (body["cwd"] as? String) ?? ""
            var cmd = ""
            if source == "claude" && !id.isEmpty {
                cmd = cwd.isEmpty ? "claude --resume \(id)" : "cd \"\(cwd)\" && claude --resume \(id)"
            } else if source == "codex" && !id.isEmpty {
                cmd = cwd.isEmpty ? "codex resume \(id)" : "cd \"\(cwd)\" && codex resume \(id)"
            } else if source == "agy" && !id.isEmpty {
                cmd = cwd.isEmpty ? "agy --resume \(id)" : "cd \"\(cwd)\" && agy --resume \(id)"
            }
            if !cmd.isEmpty {
                let escaped = cmd.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
                let proc = Process()
                proc.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
                proc.arguments = ["-e", "tell application \"Terminal\" to do script \"\(escaped)\"", "-e", "tell application \"Terminal\" to activate"]
                try? proc.run()
            }
            reply(reqId: reqId, data: ["ok": !cmd.isEmpty])

        case "openApp":
            let appName = (body["appName"] as? String) ?? "Codex"
            if appName.caseInsensitiveCompare("Codex") == .orderedSame,
               let codexURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.openai.codex") {
                NSWorkspace.shared.openApplication(at: codexURL, configuration: NSWorkspace.OpenConfiguration()) { _, _ in }
            } else {
                let appURL = URL(fileURLWithPath: "/Applications/\(appName).app")
                if FileManager.default.fileExists(atPath: appURL.path) {
                    NSWorkspace.shared.openApplication(at: appURL, configuration: NSWorkspace.OpenConfiguration()) { _, _ in }
                }
            }
            reply(reqId: reqId, data: ["ok": true])

        case "checkBridge":
            reply(reqId: reqId, data: checkBridgeStatus())

        case "installBridge":
            let ok = installBridgePlugin()
            var st = checkBridgeStatus()
            st["installOk"] = ok
            st["nodeFound"] = resolveNodeBinary() != nil
            reply(reqId: reqId, data: st)

        case "openSettings":
            let tab = body["tab"] as? String
            openSettingsWindow(tab: tab)
            reply(reqId: reqId, data: ["ok": true])

        case "quitApp":
            NSApp.terminate(nil)

        default:
            break
        }
    }

    func reply(reqId: String?, data: [String: Any]) {
        guard let reqId = reqId,
              let jsonData = try? JSONSerialization.data(withJSONObject: data),
              let jsonStr = String(data: jsonData, encoding: .utf8) else { return }
        let js = "window.__bridgeResolve && window.__bridgeResolve(\(jsonStringLiteral(reqId)), \(jsonStr));"
        webView.evaluateJavaScript(js, completionHandler: nil)
    }

    func jsonStringLiteral(_ s: String) -> String {
        guard let d = try? JSONSerialization.data(withJSONObject: [s]),
              let arr = String(data: d, encoding: .utf8),
              arr.count >= 2 else { return "\"\"" }
        return String(arr.dropFirst().dropLast())
    }

}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.run()
