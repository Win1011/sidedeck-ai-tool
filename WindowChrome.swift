import Cocoa
import WebKit
import QuartzCore
import UniformTypeIdentifiers

// Borderless panel, drag bar, and resize handles. Moved unchanged from main.swift.
func sidedeckContentTypes(_ extensions: [String]) -> [UTType] {
    extensions.compactMap { UTType(filenameExtension: $0) }
}

enum SnapEdge: String {
    case leftOutside = "left-outside"
    case leftInside = "left-inside"
    case rightOutside = "right-outside"
    case rightInside = "right-inside"
}

final class DraggableWebView: WKWebView {
    override var mouseDownCanMoveWindow: Bool { false }
    var onExternalDragState: ((Bool) -> Void)?
    var onExternalDropFiles: (([URL]) -> Void)?
    var onExternalDropText: ((String) -> Void)?

    func enableExternalDrops() {
        registerForDraggedTypes([.fileURL, .URL, .string])
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        if sender.draggingSource == nil {
            onExternalDragState?(true)
            return .copy
        }
        return super.draggingEntered(sender)
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        if sender?.draggingSource == nil {
            onExternalDragState?(false)
        }
        super.draggingExited(sender)
    }

    override func draggingEnded(_ sender: NSDraggingInfo) {
        if sender.draggingSource == nil {
            onExternalDragState?(false)
        }
        super.draggingEnded(sender)
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        if sender.draggingSource == nil {
            onExternalDragState?(false)
            let pb = sender.draggingPasteboard
            if let urls = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL], !urls.isEmpty {
                onExternalDropFiles?(urls)
                return true
            }
            if let str = pb.string(forType: .URL) ?? pb.string(forType: .string) {
                let clean = str.trimmingCharacters(in: .whitespacesAndNewlines)
                if !clean.isEmpty {
                    onExternalDropText?(clean)
                    return true
                }
            }
        }
        return super.performDragOperation(sender)
    }
}

final class ResizeHandleView: NSView {
    var isLeftEdge: Bool = false
    var onDragStart: (() -> Void)?
    var onDragDelta: ((CGFloat) -> Void)?
    var onDragEnd: (() -> Void)?
    private var lastX: CGFloat = 0

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .resizeLeftRight)
    }

    override func mouseDown(with event: NSEvent) {
        lastX = NSEvent.mouseLocation.x
        onDragStart?()
    }

    override func mouseDragged(with event: NSEvent) {
        let curX = NSEvent.mouseLocation.x
        let dx = curX - lastX
        lastX = curX
        if abs(dx) > 0.2 {
            onDragDelta?(dx)
        }
    }

    override func mouseUp(with event: NSEvent) {
        onDragEnd?()
    }
}

final class DragBarView: NSView {
    var onDragStart: (() -> Void)?
    var onDragMove: ((CGFloat, CGFloat) -> Void)?
    var onDragEnd: (() -> Void)?
    var onDoubleClick: (() -> Void)?
    private var lastLoc: NSPoint = .zero
    private var dragged = false

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .openHand)
    }

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 {
            onDoubleClick?()
            return
        }
        lastLoc = NSEvent.mouseLocation
        dragged = false
        NSCursor.closedHand.push()
        onDragStart?()
    }

    override func mouseDragged(with event: NSEvent) {
        let cur = NSEvent.mouseLocation
        let dx = cur.x - lastLoc.x
        let dy = cur.y - lastLoc.y
        lastLoc = cur
        if abs(dx) > 0.2 || abs(dy) > 0.2 {
            dragged = true
            onDragMove?(dx, dy)
        }
    }

    override func mouseUp(with event: NSEvent) {
        NSCursor.pop()
        if dragged {
            onDragEnd?()
        }
    }
}

final class FloatingPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

