import Cocoa
import WebKit
import QuartzCore
import Darwin
import SQLite3

// Snap the panel to the frontmost window. Moved unchanged from main.swift.
extension AppDelegate {
    func findTargetWindowRect() -> NSRect? {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]],
              let primaryHeight = NSScreen.screens.first?.frame.height else {
            return nil
        }
        let front = activeTargetAppName()
        // 1. Highest priority: exact PID of the currently / most-recently active followed app (works even when Codex is named ChatGPT!)
        if lastActiveTargetPid > 0 {
            var bestRect: NSRect?
            var bestArea: CGFloat = 0
            for win in list {
                let pid = (win[kCGWindowOwnerPID as String] as? pid_t) ?? 0
                if pid != lastActiveTargetPid { continue }
                let layer = (win[kCGWindowLayer as String] as? Int) ?? 1
                if layer != 0 { continue }
                guard let boundsDict = win[kCGWindowBounds as String] as? [String: Any],
                      let cgRect = CGRect(dictionaryRepresentation: boundsDict as CFDictionary) else { continue }
                if cgRect.width < 320 || cgRect.height < 320 { continue }
                let area = cgRect.width * cgRect.height
                if area > bestArea {
                    bestArea = area
                    let cocoaY = primaryHeight - cgRect.origin.y - cgRect.height
                    bestRect = NSRect(x: cgRect.origin.x, y: cocoaY, width: cgRect.width, height: cgRect.height)
                }
            }
            if let r = bestRect { return r }
        }

        var orderedTargets = enabledFollowApps()
        let preferred = (front != nil && front != "__self__" && front != "__any__") ? front : lastActiveTargetApp
        if let f = preferred {
            orderedTargets.removeAll { $0.caseInsensitiveCompare(f) == .orderedSame }
            orderedTargets.insert(f, at: 0)
        }
        for target in orderedTargets {
            var bestRect: NSRect?
            var bestArea: CGFloat = 0
            for win in list {
                let owner = (win[kCGWindowOwnerName as String] as? String) ?? ""
                if owner.caseInsensitiveCompare(target) != .orderedSame { continue }
                let layer = (win[kCGWindowLayer as String] as? Int) ?? 1
                if layer != 0 { continue }
                guard let boundsDict = win[kCGWindowBounds as String] as? [String: Any],
                      let cgRect = CGRect(dictionaryRepresentation: boundsDict as CFDictionary) else { continue }
                if cgRect.width < 320 || cgRect.height < 320 { continue }
                let area = cgRect.width * cgRect.height
                if area > bestArea {
                    bestArea = area
                    let cocoaY = primaryHeight - cgRect.origin.y - cgRect.height
                    bestRect = NSRect(x: cgRect.origin.x, y: cocoaY, width: cgRect.width, height: cgRect.height)
                }
            }
            if let r = bestRect { return r }
        }
        return nil
    }

    func frameForEdge(_ edge: SnapEdge, targetRect: NSRect, width w: CGFloat) -> NSRect {
        let screen = NSScreen.screens.first(where: { $0.frame.intersects(targetRect) }) ?? NSScreen.main ?? NSScreen.screens.first
        let screenFrame = screen?.frame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let isFullScreenTarget = targetRect.height >= screenFrame.height - 4
        let bounds = isFullScreenTarget ? screenFrame : (screen?.visibleFrame ?? screenFrame)
        let gap: CGFloat = 0

        var desiredX: CGFloat
        switch edge {
        case .leftOutside:
            desiredX = targetRect.minX - w - gap
            if desiredX < bounds.minX {
                desiredX = bounds.minX
            }
        case .leftInside:
            desiredX = max(bounds.minX, targetRect.minX)
        case .rightOutside:
            desiredX = targetRect.maxX + gap
            if desiredX + w > bounds.maxX {
                desiredX = bounds.maxX - w
            }
        case .rightInside:
            desiredX = min(bounds.maxX - w, targetRect.maxX - w)
        }

        let clampedBottom = max(bounds.minY, targetRect.minY)
        let clampedTop = min(bounds.maxY, targetRect.maxY)
        let desiredH = max(320, clampedTop - clampedBottom)
        return NSRect(x: desiredX, y: clampedBottom, width: w, height: desiredH)
    }

    func animatePanel(to rect: NSRect, duration: TimeInterval) {
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = duration
            ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
            panel.animator().setFrame(rect, display: true)
        }
    }

    func snapToTargetWindow(animated: Bool, force: Bool) {
        let w = isCollapsed ? collapsedWidth : expandedWidth
        guard let targetRect = findTargetWindowRect() else {
            if !force { return }
            let screen = panel.screen ?? NSScreen.main ?? NSScreen.screens.first
            let vf = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
            let fallback = NSRect(x: vf.minX + 8, y: vf.minY + 8, width: w, height: vf.height - 16)
            if animated { animatePanel(to: fallback, duration: 0.18) }
            else { panel.setFrame(fallback, display: true, animate: false) }
            return
        }

        let targetChanged =
            abs(targetRect.origin.x - lastTargetRect.origin.x) > 1 ||
            abs(targetRect.origin.y - lastTargetRect.origin.y) > 1 ||
            abs(targetRect.width - lastTargetRect.width) > 1 ||
            abs(targetRect.height - lastTargetRect.height) > 1

        if !force && !targetChanged { return }
        lastTargetRect = targetRect

        let nextFrame = frameForEdge(snapEdge, targetRect: targetRect, width: w)
        if animated {
            animatePanel(to: nextFrame, duration: 0.18)
        } else {
            panel.setFrame(nextFrame, display: true, animate: false)
        }
    }

    // Detect closest snap edge after user drags the sidebar
    func evaluateSmartSnapAfterDrag() {
        guard let targetRect = findTargetWindowRect() else {
            isPinned = false
            saveWindowPrefs()
            return
        }
        let f = panel.frame
        let threshold: CGFloat = 95

        // Also check vertical overlap so dragging far above/below doesn't snap unexpectedly
        let verticalOverlap = min(f.maxY, targetRect.maxY) - max(f.minY, targetRect.minY)
        if verticalOverlap < 80 {
            isPinned = false
            saveWindowPrefs()
            return
        }

        let candidates: [(SnapEdge, CGFloat)] = [
            (.leftOutside,  abs(f.maxX - targetRect.minX)),
            (.leftInside,   abs(f.minX - targetRect.minX)),
            (.rightOutside, abs(f.minX - targetRect.maxX)),
            (.rightInside,  abs(f.maxX - targetRect.maxX)),
        ]

        // If user dragged clearly to the left of the target window (even near screen edge), prefer leftOutside
        if f.midX < targetRect.minX && (targetRect.minX - f.maxX) < threshold {
            snapEdge = .leftOutside
            isPinned = true
            saveWindowPrefs()
            let dest = frameForEdge(snapEdge, targetRect: targetRect, width: f.width)
            lastTargetRect = targetRect
            animatePanel(to: dest, duration: 0.18)
            return
        }

        if let best = candidates.min(by: { $0.1 < $1.1 }), best.1 <= threshold {
            snapEdge = best.0
            isPinned = true
            saveWindowPrefs()
            let dest = frameForEdge(snapEdge, targetRect: targetRect, width: f.width)
            lastTargetRect = targetRect
            animatePanel(to: dest, duration: 0.18)
        } else {
            isPinned = false
            saveWindowPrefs()
        }
    }

    func notifySnapStateToWeb() {
        let js = "window.__onNativeSnap && window.__onNativeSnap(\(isPinned ? "true" : "false"), \(jsonStringLiteral(snapEdge.rawValue)));"
        webView.evaluateJavaScript(js, completionHandler: nil)
    }

}
