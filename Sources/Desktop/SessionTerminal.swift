import AppKit
import TianshuCore

import SwiftTerm

final class SessionTerminal: NSObject, NSWindowDelegate, TerminalViewDelegate, LocalProcessTerminalViewDelegate {
    private let window: NSWindow!
    private let terminal: LocalProcessTerminalView
    private let arguments: [String]
    private let executable: String
    var onExit: ((Int32?) -> Void)?
    var onClose: (() -> Void)?
    private let endedTitle: String
    var active: Bool { terminal.process.running }

    init(arguments: [String], title: String, endedTitle: String, embedded: Bool = false) {
        executable = "/usr/bin/ssh"
        self.endedTitle = endedTitle
        self.arguments = arguments
        let screen = NSScreen.main?.visibleFrame.size ?? NSSize(width: 1280, height: 800)
        let frame = NSRect(x: 0, y: 0, width: min(1180, screen.width - 36), height: min(690, screen.height - 62))
        window = embedded ? nil : NSWindow(contentRect: frame, styleMask: [.titled, .closable, .resizable],
                          backing: .buffered, defer: false)
        terminal = LocalProcessTerminalView(frame: frame, font: .monospacedSystemFont(ofSize: embedded ? 13 : 11, weight: .regular),
                     options: TerminalOptions(termName: "xterm-256color", scrollback: embedded ? 10000 : 500,
                                              enableSixelReported: false))
        super.init()
        if embedded {
            terminal.nativeBackgroundColor = rgb(0x10151D)
            terminal.nativeForegroundColor = rgb(0xE1E6ED)
            terminal.autoresizingMask = [.width,.height]
            terminal.terminalDelegate = self
            terminal.processDelegate = self
            return
        }
        window.collectionBehavior.insert(.fullScreenPrimary)
        window.title = title
        window.setAccessibilityLabel(title)
        window.isReleasedWhenClosed = false
        window.contentMinSize = NSSize(width: min(760, frame.width), height: min(450, frame.height))
        terminal.nativeBackgroundColor = NSColor(srgbRed: 0.06, green: 0.09, blue: 0.12, alpha: 1)
        terminal.nativeForegroundColor = NSColor(srgbRed: 0.92, green: 0.94, blue: 0.97, alpha: 1)
        terminal.autoresizingMask = [.width, .height]
        window.contentView = terminal
        window.delegate = self
        terminal.terminalDelegate = self
        terminal.processDelegate = self
        window.center()
    }

    func attach(to view: NSView) {
        precondition(window == nil)
        terminal.frame = view.bounds
        view.addSubview(terminal)
        view.window?.makeFirstResponder(terminal)
    }

    func stopEmbedded() {
        precondition(window == nil)
        onExit = nil
        if active { terminal.terminate() }
        terminal.removeFromSuperview()
    }

    func start() {
        if window != nil { bringToFront() }
        terminal.startProcess(executable: executable, args: arguments)
    }

    func adjustFont(step: CGFloat) {
        let size = step == 0 ? (window == nil ? 13 : 11) : min(32, max(8, terminal.font.pointSize + step))
        terminal.font = .monospacedSystemFont(ofSize: size, weight: .regular)
    }

    func bringToFront() {
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(terminal)
    }

    func windowWillClose(_ notification: Notification) {
        if active { terminal.terminate() }
        onClose?()
    }

    func send(source: TerminalView, data: ArraySlice<UInt8>) {
        terminal.send(source: source, data: data)
    }
    func sizeChanged(source: TerminalView, newCols: Int, newRows: Int) {
        terminal.sizeChanged(source: source, newCols: newCols, newRows: newRows)
    }
    func sizeChanged(source: LocalProcessTerminalView, newCols: Int, newRows: Int) {}
    func setTerminalTitle(source: TerminalView, title: String) {
    }
    func setTerminalTitle(source: LocalProcessTerminalView, title: String) {}
    func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}
    func scrolled(source: TerminalView, position: Double) {}
    func rangeChanged(source: TerminalView, startY: Int, endY: Int) {}
    func requestOpenLink(source: TerminalView, link: String, params: [String: String]) {}
    func bell(source: TerminalView) {}
    func clipboardCopy(source: TerminalView, content: Data) {}
    func clipboardRead(source: TerminalView) -> Data? { nil }
    func iTermContent(source: TerminalView, content: ArraySlice<UInt8>) {}

    func processTerminated(source: TerminalView, exitCode: Int32?) {
        window?.title = endedTitle
        // This SwiftTerm build delivers the waitpid status on macOS.
        let status = exitCode.map { ($0 & 0x7f) == 0 ? ($0 >> 8) & 0xff : 128 + ($0 & 0x7f) }
        onExit?(status)
    }
}
