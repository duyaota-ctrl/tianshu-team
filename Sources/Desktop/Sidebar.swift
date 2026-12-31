import AppKit
import TianshuCore

// nil scope orders groups. A named scope orders only the environments in that group.
struct SidebarItem: Equatable {
    let scope: String?
    let name: String
}

struct SidebarOrder: Codable, Equatable {
    var groups: [String] = []
    var rows: [String: [String]] = [:]

    subscript(scope: String?) -> [String] {
        get { if let scope { return rows[scope] ?? [] }; return groups }
        set {
            if let scope { rows[scope] = newValue.isEmpty ? nil : newValue }
            else { groups = newValue }
        }
    }

    func ordered(_ names: [String], in scope: String?) -> [String] {
        var remaining = Set(names)
        return (self[scope] + names).filter { remaining.remove($0) != nil }
    }

    mutating func renameGroup(_ old: String, to new: String) {
        groups = groups.map { $0 == old ? new : $0 }
        rows[new] = rows.removeValue(forKey: old)
    }

    static let key = "sidebarOrder.v1"
    static func load() -> SidebarOrder {
        guard let data = UserDefaults.standard.data(forKey: key),
              let result = try? JSONDecoder().decode(Self.self, from: data) else { return Self() }
        return result
    }
    func save() {
        if let data = try? JSONEncoder().encode(self) { UserDefaults.standard.set(data, forKey: Self.key) }
    }
}

class SidebarButton: NSButton {
    var sidebarItem: SidebarItem?

    override func mouseDown(with event: NSEvent) {
        guard isEnabled, sidebarItem != nil, let list = superview as? FlippedList,
              !event.modifierFlags.contains(.control) else { super.mouseDown(with: event); return }
        list.track(self, from: event)
    }
}

final class GroupHeadingButton: SidebarButton {
    override func rightMouseDown(with event: NSEvent) {
        guard let menu = menu else { return }
        NSMenu.popUpContextMenu(menu, with: event, for: self)
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        addCursorRect(bounds, cursor: .pointingHand)
    }
}

final class FlippedList: NSView {
    override var isFlipped: Bool { true }
    private(set) weak var hoveredButton: ConsoleButton?
    var onMove: ((SidebarItem, Int) -> Void)?

    // Use the same slot for the insertion line and the actual drop, including collapsed groups.
    private func destination(for source: SidebarButton, at point: NSPoint) -> (Int, CGFloat)? {
        guard let item = source.sidebarItem, visibleRect.contains(point) else { return nil }
        let siblings = subviews.compactMap { $0 as? SidebarButton }.filter {
            guard let key = $0.sidebarItem else { return false }
            return key.scope == item.scope
        }
        guard let first = siblings.first, let last = siblings.last,
              let from = siblings.firstIndex(of: source) else { return nil }
        if item.scope != nil && !(first.frame.minY - 6 ... last.frame.maxY + 6).contains(point.y) { return nil }
        let slot = siblings.firstIndex { point.y < $0.frame.midY } ?? siblings.count
        let index = slot > from ? slot - 1 : slot
        let bottom = item.scope == nil ? bounds.height - 3 : last.frame.maxY
        let line = slot < siblings.count ? siblings[slot].frame.minY - 1 : bottom
        return (index, max(1, line))
    }

    // A drag must never dispatch the button action, which could initiate an SSH login.
    func track(_ source: SidebarButton, from down: NSEvent) {
        guard let window, let item = source.sidebarItem else { return }
        let start = down.locationInWindow
        var location = start
        var dragging = false
        var lastScroll: TimeInterval = 0
        let line = NSView(frame: NSRect(x: 4, y: 0, width: bounds.width - 8, height: 2))
        line.wantsLayer = true
        line.layer?.backgroundColor = rgb(0x6EC9FA).cgColor
        line.layer?.cornerRadius = 1
        defer {
            if dragging {
                line.removeFromSuperview()
                source.alphaValue = 1
                NSCursor.pop()
                refreshHover()
            }
        }
        while window.isKeyWindow && self.window === window {
            let event = window.nextEvent(matching: [.leftMouseDragged, .leftMouseUp, .keyDown],
                                         until: Date(timeIntervalSinceNow: 0.04), inMode: .eventTracking, dequeue: true)
            if event?.type == .keyDown {
                if event?.keyCode == 53 { return }
                continue
            }
            if let event { location = event.locationInWindow }
            if !dragging {
                if hypot(location.x - start.x, location.y - start.y) < 5 {
                    if event?.type == .leftMouseUp {
                        if source.bounds.contains(source.convert(location, from: nil)) { source.performClick(nil) }
                        return
                    }
                    continue
                }
                guard onMove != nil else { return }
                dragging = true
                NSCursor.closedHand.push()
                source.alphaValue = 0.55
                addSubview(line)
            }
            var point = convert(location, from: nil)
            if event?.type == .leftMouseUp {
                if let (index, _) = destination(for: source, at: point) { onMove?(item, index) }
                return
            }
            if let clip = enclosingScrollView?.contentView, visibleRect.contains(point) {
                let delta: CGFloat = point.y < visibleRect.minY + 22 ? -10 : (point.y > visibleRect.maxY - 22 ? 10 : 0)
                let now = ProcessInfo.processInfo.systemUptime
                if delta != 0 && now - lastScroll >= 0.03 {
                    lastScroll = now
                    var proposed = clip.bounds
                    proposed.origin.y += delta
                    clip.scroll(to: clip.constrainBoundsRect(proposed).origin)
                    point = convert(location, from: nil)
                }
            }
            let drop = destination(for: source, at: point)
            line.isHidden = drop == nil
            if let (_, y) = drop { line.setFrameOrigin(NSPoint(x: 4, y: y - 1)) }
        }
    }

    // Scrolling can move a row out from under a stationary mouse without an exit event.
    func refreshHover() {
        var next: ConsoleButton?
        if let window, window.isKeyWindow {
            let point = convert(window.mouseLocationOutsideOfEventStream, from: nil)
            if visibleRect.contains(point) {
                next = subviews.first { $0.frame.contains(point) } as? ConsoleButton
            }
        }
        guard next !== hoveredButton else { return }
        hoveredButton?.needsDisplay = true
        hoveredButton = next
        next?.needsDisplay = true
    }
}

func rgb(_ hex: Int, _ alpha: CGFloat = 1) -> NSColor {
    NSColor(srgbRed: CGFloat(hex >> 16 & 255) / 255, green: CGFloat(hex >> 8 & 255) / 255,
            blue: CGFloat(hex & 255) / 255, alpha: alpha)
}

func adaptive(_ light: Int, _ dark: Int) -> NSColor {
    NSColor(name: nil) { appearance in
        rgb(appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light)
    }
}

final class Surface: NSView {
    let color: NSColor
    init(_ frame: NSRect, color: NSColor, radius: CGFloat = 0) {
        self.color = color
        super.init(frame: frame)
        wantsLayer = true
        layer?.cornerRadius = radius
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = true
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is unsupported") }
    override func draw(_ dirtyRect: NSRect) {
        color.setFill()
        dirtyRect.fill()
    }
}

final class ConsoleButton: SidebarButton {
    enum Look { case navigation, primary, rail, neutral, console, run, tab }
    var look: Look = .neutral
    var symbol: String = ""
    var caption: String?
    private var hoverArea: NSTrackingArea?
    private var pointerInside = false
    private var hovered: Bool {
        if let list = superview as? FlippedList { return list.hoveredButton === self }
        return pointerInside
    }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverArea { removeTrackingArea(hoverArea) }
        let area = NSTrackingArea(rect: .zero, options: [.activeInKeyWindow, .mouseEnteredAndExited, .inVisibleRect], owner: self)
        addTrackingArea(area)
        hoverArea = area
    }
    private func updateHover(_ inside: Bool) {
        if let list = superview as? FlippedList {
            list.refreshHover()
            return
        }
        pointerInside = inside
        needsDisplay = true
    }
    override func mouseEntered(with event: NSEvent) { updateHover(true) }
    override func mouseExited(with event: NSEvent) { updateHover(false) }
    override func draw(_ dirtyRect: NSRect) {
        let selected = (look == .navigation || look == .tab) && state == .on
        let over = isEnabled && (hovered || isHighlighted)
        let fill: NSColor, ink: NSColor
        switch look {
        case .tab:
            fill = selected ? rgb(0x202B37) : (over ? rgb(0x1A222E) : .clear)
            ink = selected ? rgb(0xDDF7F4) : rgb(0xACB9CA)
        case .navigation:
            fill = selected ? rgb(0x1E393B) : (over ? rgb(0x242F3F) : .clear)
            ink = selected ? rgb(0xB6F7E9) : rgb(0xC0CBDA)
        case .rail:
            fill = over ? rgb(0x304053) : rgb(0x242F3D); ink = rgb(0xDAE3ED)
        case .primary:
            fill = over ? rgb(0x90F2D9) : rgb(0x62E0BF); ink = rgb(0x092C26)
        case .run:
            fill = isEnabled ? (over ? rgb(0xABEBDE) : rgb(0x78DFCE)) : rgb(0x283444)
            ink = isEnabled ? rgb(0x222139) : rgb(0xB3B6C9)
        case .console:
            fill = over ? rgb(0x2B3948) : .clear; ink = rgb(0xBDC9D9)
        case .neutral:
            fill = over ? rgb(0x2C3949) : rgb(0x202936)
            ink = rgb(0xCCDAE9)
        }
        fill.setFill()
        NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 7, yRadius: 7).fill()
        if selected && look == .tab {
            rgb(0x5DDBBE).setFill()
            NSBezierPath(roundedRect: NSRect(x: 9, y: 0, width: bounds.width-18, height: 2), xRadius: 1,yRadius: 1).fill()
        } else if selected {
            rgb(0x5DDBBE).setFill()
            NSBezierPath(roundedRect: NSRect(x: 1, y: 6, width: 3, height: bounds.height - 12), xRadius: 1.5, yRadius: 1.5).fill()
        }
        let color = isEnabled ? ink : ink.withAlphaComponent(0.62)
        let text = caption ?? title
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byTruncatingTail
        let attrs: [NSAttributedString.Key: Any] = [.paragraphStyle: paragraph, .font: font ?? NSFont.systemFont(ofSize: 12, weight: .medium),
                                                     .foregroundColor: color]
        let size = (text as NSString).size(withAttributes: attrs)
        let icon: CGFloat = 14
        let leftAligned = look == .navigation || look == .tab
        let lead: CGFloat = leftAligned ? 13 : max(5, (bounds.width - size.width - icon - (text.isEmpty ? 0 : 7)) / 2)
        if let img = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(paletteColors: [selected ? rgb(0x63DFC3) : color])) {
            img.draw(in: NSRect(x: lead, y: (bounds.height-icon)/2, width: icon, height: icon),
                     from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        }
        let x = lead + icon + (leftAligned ? 11 : 7)
        NSGraphicsContext.saveGraphicsState()
        NSBezierPath(rect: NSRect(x: x, y: 0, width: max(0,bounds.width-x-6), height: bounds.height)).addClip()
        let titleRect = NSRect(x: x, y: (bounds.height-size.height)/2, width: max(0, bounds.width-x-(look == .tab && tag > 0 ? 30 : 5)), height: ceil(size.height)+1)
        (text as NSString).draw(in: titleRect, withAttributes: attrs)
        NSGraphicsContext.restoreGraphicsState()
    }
}

// History contains submitted input only, scoped to a single environment and app session.
