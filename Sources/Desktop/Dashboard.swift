import AppKit
import TianshuCore

func alert(_ title: String, _ message: String, style: NSAlert.Style = .informational) -> NSAlert {
    let box = NSAlert()
    box.messageText = title
    box.informativeText = message
    box.alertStyle = style
    NSApp.activate(ignoringOtherApps: true)
    return box
}

final class Dashboard: NSObject, NSApplicationDelegate, NSSearchFieldDelegate, NSWindowDelegate {
    // Slot zero is the persistent command workbench. Each additional tab owns a
    // separate PTY and immutable destination, even if the sidebar is reordered.
    private final class ShellTab {
        let profile: EnvironmentProfile
        let session: SessionTerminal
        let number: Int
        var ended = false
        init(profile: EnvironmentProfile, session: SessionTerminal, number: Int) {
            self.profile = profile
            self.session = session
            self.number = number
        }
    }
    private let workbench = NSView()
    private let terminalPane = NSView()
    private let terminalHeader = NSTextField(labelWithString: "")
    private let terminalHint = NSTextField(labelWithString: "")
    private let terminalBody = NSView()
    private let tabsScroll = NSScrollView()
    private let tabsStrip = NSView()
    private var addTabButton: NSButton!
    private var slots = [ShellTab]()
    private var openingTerminal = false
    private var tabNumber = 0
    private var selectedSlot = 0
    private var frontTab: ShellTab? { selectedSlot == 0 ? nil : slots[selectedSlot-1] }

    private func buildTabs(in base: NSView) {
        let bar = Surface(rect(250,635,834,43), color: rgb(0x121721))
        bar.autoresizingMask = [.width,.minYMargin]
        base.addSubview(bar)
        tabsScroll.frame = rect(12,0,662,43)
        tabsScroll.drawsBackground = false
        tabsScroll.autoresizingMask = [.width]
        tabsScroll.documentView = tabsStrip
        bar.addSubview(tabsScroll)
        addTabButton = actionButton("新建终端", "plus", .console, #selector(newTerminal), rect(713,6,108,31), in: bar)
        addTabButton.autoresizingMask = [.minXMargin]
        addTabButton.toolTip = "新建 SSH 终端（⌘T），按住 ⌥ 点击可保留原始登录方式"
        let list = actionButton("", "chevron.down", .console, #selector(listTabs(_:)), rect(678,6,32,31), in: bar)
        list.setAccessibilityLabel("所有标签")
        list.toolTip = "所有标签 · ⌃Tab 切换 · ⌘1–9 跳转"
        list.autoresizingMask = [.minXMargin]
        let line = Surface(rect(0,0,834,1), color: rgb(0x29313E))
        line.autoresizingMask = [.width]
        bar.addSubview(line)
        terminalPane.frame = workbench.frame
        terminalPane.autoresizingMask = [.width,.height]
        terminalPane.isHidden = true
        base.addSubview(terminalPane)
        label(terminalHeader, rect(22,593,792,25), .systemFont(ofSize: 17, weight: .semibold), in: terminalPane)
        label(terminalHint, rect(23,571,792,19), .monospacedSystemFont(ofSize: 12, weight: .regular), in: terminalPane)
        for v in [terminalHeader,terminalHint] { v.autoresizingMask = [.width,.minYMargin] }
        terminalBody.frame = rect(18,14,798,542)
        terminalBody.autoresizingMask = [.width,.height]
        terminalPane.addSubview(terminalBody)
        rebuildTabs()
    }

    private func rebuildTabs() {
        tabsStrip.subviews = []
        var x: CGFloat = 0
        var selected = NSRect.zero
        for i in 0...slots.count {
            let tab = i == 0 ? nil : slots[i-1]
            let title = tab.map { "\($0.number)  \($0.profile.name)" } ?? "工作台"
            let w: CGFloat = tab == nil ? 112 : 191
            let frame = rect(x,3,w,37)
            let b = actionButton(title, tab == nil ? "square.grid.2x2" : (tab!.ended ? "stop.circle" : "terminal"),
                                 .tab, #selector(pickTab(_:)), frame, in: tabsStrip)
            b.tag = i
            b.state = i == selectedSlot ? .on : .off
            if b.state == .on { selected = frame }
            b.toolTip = tab.map { $0.profile.name + " · " + $0.profile.host + ($0.ended ? " · 已退出" : "") } ?? "返回工作台（⌘1）"
            if let tab {
                let close = actionButton("", "xmark", .console, #selector(closeTabButton(_:)), rect(x+w-29,10,23,23), in: tabsStrip)
                close.tag = i
                close.toolTip = "关闭 " + tab.profile.name + "（⌘W）"
                close.setAccessibilityLabel("关闭终端 " + title)
            }
            x += w+4
        }
        tabsStrip.setFrameSize(NSSize(width: x, height: 43))
        tabsStrip.scrollToVisible(selected)
        let tab = frontTab
        workbench.isHidden = tab != nil
        terminalPane.isHidden = tab == nil
        addTabButton.isEnabled = (tab?.profile ?? profiles[current]).isWorkbench && !busy && !openingTerminal
        if let tab {
            terminalHeader.stringValue = tab.profile.name + "  ·  SSH " + String(tab.number)
            terminalHint.stringValue = tab.profile.host + (tab.ended ? "  ·  已退出，⌘T 新建终端" : "  ·  交互式 Shell")
            terminalHint.textColor = tab.ended ? rgb(0xF4B982) : rgb(0x7FCFC7)
        }
        for b in navButtons {
            b.state = (tab.map { profiles[b.tag] == $0.profile } ?? (b.tag == current)) ? .on : .off
        }
    }

    private func selectSlot(_ index: Int) {
        guard (0...slots.count).contains(index) else { return }
        selectedSlot = index
        window.makeFirstResponder(nil)
        terminalBody.subviews = []
        rebuildTabs()
        if let tab = frontTab {
            tab.session.attach(to: terminalBody)
        } else if profiles[current].isWorkbench { focusCommandInput() }
    }

    @objc private func listTabs(_ sender: NSButton) {
        let menu = NSMenu()
        for i in 0...slots.count {
            let title = i == 0 ? "工作台" : "\(slots[i-1].number)  " + slots[i-1].profile.name + (slots[i-1].ended ? " · 已退出" : "")
            let item = menu.addItem(withTitle: title, action: #selector(pickTab(_:)), keyEquivalent: i < 8 ? String(i+1) : "")
            item.tag = i
            item.target = self
            item.state = i == selectedSlot ? .on : .off
        }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.height+4), in: sender)
    }

    @objc private func pickTab(_ sender: Any) { selectSlot((sender as? NSMenuItem)?.tag ?? (sender as? NSButton)?.tag ?? 0) }
    @objc private func closeTabButton(_ sender: NSButton) { closeSlot(sender.tag) }
    @objc func newTerminal() {
        guard !busy, window.attachedSheet == nil, NSApp.keyWindow === window else { return }
        let profile = frontTab?.profile ?? profiles[current]
        guard profile.isWorkbench else { NSSound.beep(); return }
        guard !openingTerminal else { return }
        let original = profile.commandHost.interactiveArguments
        if NSApp.currentEvent?.modifierFlags.contains(.option) == true {
            launchTab(profile, arguments: original)
            return
        }
        openingTerminal = true
        addTabButton.isEnabled = false
        // OpenSSH forbids combining a configured RemoteCommand with a command argument.
        // Inspect effective local settings off the main thread. Fail open to plain SSH.
        async({
            guard let config = try? localProcess("/usr/bin/ssh", ["-G"] + original, deadline: 3),
                  config.status == 0,
                  !config.output.split(separator: "\n").contains(where: { $0.hasPrefix("remotecommand ") })
            else { return original }
            return original + [InteractiveCompletion.command]
        }) { result in
            self.openingTerminal = false
            let active = self.frontTab?.profile ?? self.profiles[self.current]
            self.addTabButton.isEnabled = active.isWorkbench && !self.busy
            guard active == profile, !self.busy, self.window.attachedSheet == nil else { return }
            self.launchTab(profile, arguments: (try? result.get()) ?? original)
        }
    }

    private func launchTab(_ profile: EnvironmentProfile, arguments: [String]) {
        tabNumber += 1
        let session = SessionTerminal(arguments: arguments, title: profile.name, endedTitle: "已退出", embedded: true)
        let tab = ShellTab(profile: profile, session: session, number: tabNumber)
        slots.append(tab)
        session.onExit = { [weak self, weak tab] _ in
            DispatchQueue.main.async {
                guard let self, let tab, self.slots.contains(where: { $0 === tab }) else { return }
                tab.ended = true
                self.rebuildTabs()
            }
        }
        selectSlot(slots.count)
        session.start()
    }

    private func closeSlot(_ index: Int) {
        guard index > 0, index <= slots.count else { return }
        let tab = slots[index-1]
        if tab.session.active {
            let alert = NSAlert()
            alert.messageText = "关闭 \(tab.profile.name) 的终端 \(tab.number)？"
            alert.informativeText = "这个终端中的交互会话将结束。其他标签会保留。"
            alert.addButton(withTitle: "取消")
            alert.addButton(withTitle: "关闭终端")
            guard alert.runModal() == .alertSecondButtonReturn else { return }
        }
        tab.session.stopEmbedded()
        slots.remove(at: index-1)
        selectSlot(index < selectedSlot ? selectedSlot-1 : min(selectedSlot, slots.count))
    }

    private func tabKey(_ event: NSEvent) -> Bool {
        guard window.attachedSheet == nil, NSApp.modalWindow == nil else { return false }
        let mods = event.modifierFlags.intersection([.command,.option,.shift,.control])
        let key = event.charactersIgnoringModifiers?.lowercased() ?? ""
        if mods == .command {
            if key == "t" { newTerminal(); return true }
            if key == "w" && !slots.isEmpty {
                if selectedSlot > 0 { closeSlot(selectedSlot) } else { NSSound.beep() }
                return true
            }
            if let digit = Int(key), (1...9).contains(digit) {
                selectSlot(digit == 9 ? slots.count : digit-1)
                return true
            }
        }
        if event.keyCode == 48 && (mods == .control || mods == [.control, .shift]) {
            selectSlot((selectedSlot + (mods.contains(.shift) ? slots.count : 1)) % (slots.count+1))
            return true
        }
        return false
    }

    private let profileFile = EnvironmentProfile.file
    private var profiles: [EnvironmentProfile] = [.empty]
    private var custom: [EnvironmentProfile] = []
    private var profileTimer: Timer?
    private var profileBytes: Data?
    private var pendingBytes: Data?
    private var editorIndexes: [UUID: Int] = [:]

    private var current = 0
    private var running = Set<Int>()
    private struct InputContext: Hashable {
        let environment: Int
        let shell: Bool
    }
    private var shellEnvironments = Set<Int>()
    private var directories: [Int: ShellDirectory] = [:]
    private let pathLabel = NSTextField(labelWithString: "")
    private let outputScroll = NSScrollView()
    private var shellDirectory: ShellDirectory? {
        guard profiles[current].isWorkbench, inputContext.shell else { return nil }
        return directories[current] ?? ShellDirectory()
    }
    private var inputContext: InputContext {
        InputContext(environment: current, shell: !profiles[current].kubectl || shellEnvironments.contains(current))
    }
    private var inputProfile: EnvironmentProfile {
        let profile = profiles[current]
        guard profile.kubectl && inputContext.shell else { return profile }
        return EnvironmentProfile(name: profile.name, host: profile.host, kubectl: false, kubeconfig: "", namespace: "")
    }
    private var drafts: [InputContext: String] = [:]
    private var results: [Int: String] = [:]
    private var commandSummary: [Int: String] = [:]
    private var completionID: UUID?
    private var hintID: UUID?
    private let completionHint = NSTextField(labelWithString: "")
    private let composer = NSView()
    private let search = NSSearchField()
    private let presets = NSPopUpButton(frame: .zero, pullsDown: false)
    private let outputLabel = NSTextField(labelWithString: "输出")
    private var copyButton: NSButton!
    private var yamlButton: NSButton!
    private let startPanel = NSView()
    private let startTitle = NSTextField(labelWithString: "")
    private let startHint = NSTextField(labelWithString: "")
    private var captures: [Int: CommandCapture] = [:]
    private var displayedCapture: CommandCapture?
    private var busy = false
    private var verified = false
    private var window: NSWindow!
    private var editors: [UUID: SessionTerminal] = [:]
    private let nav = NSScrollView()
    private var sidebarOrder = SidebarOrder.load()
    private var folded = Set(UserDefaults.standard.stringArray(forKey: "foldedGroups") ?? [])
    private let heading = NSTextField(labelWithString: "命令工作台")
    private var recentButton: NSButton!
    private var commands: [Int: SessionJob] = [:]
    // Only the visible profile needs a preflight. Submitted commands survive navigation.
    private var inspection: SessionJob?
    private var progressTimer: Timer?
    private var navButtons: [NSButton] = []
    private let name = NSTextField(labelWithString: "")
    private let detail = NSTextField(labelWithString: "")
    private let status = NSTextField(labelWithString: "")
    private let spinner = NSProgressIndicator()
    private let modeControl = NSPopUpButton(frame: .zero, pullsDown: false)
    private let command = NSTextField(string: "")
    let commandEditor = CommandEditor(frame: .zero)
    private var history: [InputContext: CommandHistory] = [:]
    private let output = CommandOutputView(usingTextLayoutManager: true)
    private let outputReader: OperationQueue = {
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        queue.qualityOfService = .userInitiated
        return queue
    }()
    private var loadingOutput: UUID?
    private var runButton: NSButton!
    private var connectButton: NSButton!
    private var editButton: NSButton!
    private var addButton: NSButton!

    func applicationDidFinishLaunching(_ notification: Notification) {
        var loadError: String?
        if FileManager.default.fileExists(atPath: profileFile.path) {
            do {
                let bytes = try Data(contentsOf: profileFile)
                custom = try EnvironmentProfile.decode(bytes)
                profiles = EnvironmentProfile.expanded(custom)
                profileBytes = bytes
            } catch { loadError = error.localizedDescription }
        }
        buildWindow()
        NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, event.window === self.window else { return event }
            if self.tabKey(event) { return nil }
            guard self.window.firstResponder === self.commandEditor else { return event }
            if event.modifierFlags.intersection([.command, .control, .shift, .option]).isEmpty,
               !self.commandEditor.hasMarkedText() {
                if event.keyCode == 116 { self.outputScroll.pageUp(nil); return nil }
                if event.keyCode == 121 { self.outputScroll.pageDown(nil); return nil }
            }
            return self.commandEditor.handleEditingKey(event) ? nil : event
        }
        choose(0, connect: false)
        if let loadError { displayOutput("环境配置读取失败，请修正 " + profileFile.path + "\n" + loadError) }
        // Sample the small JSON file by path so atomic replacements and in-place
        // writes both work. Default run-loop mode also defers updates during menus.
        profileTimer = Timer.scheduledTimer(withTimeInterval: 0.75, repeats: true) { [weak self] _ in
            self?.pollProfiles()
        }
        profileTimer?.tolerance = 0.15
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    private func confirmTerminalExit() -> Bool {
        let active = slots.filter { $0.session.active }.count
        guard active > 0 else { return true }
        let alert = NSAlert()
        alert.messageText = "结束 \(active) 个正在运行的终端？"
        alert.informativeText = "关闭主窗口会结束这些交互会话，并清空本次工作台的临时输出。"
        alert.addButton(withTitle: "取消")
        alert.addButton(withTitle: "结束并退出")
        return alert.runModal() == .alertSecondButtonReturn
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard confirmTerminalExit() else { return false }
        slots.forEach { $0.session.stopEmbedded() }
        slots.removeAll()
        selectedSlot = 0
        return true
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        confirmTerminalExit() ? .terminateNow : .terminateCancel
    }

    func applicationWillTerminate(_ notification: Notification) {
        profileTimer?.invalidate()
        for tab in slots { tab.session.stopEmbedded() }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    private func rect(_ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat) -> NSRect {
        NSRect(x: x, y: y, width: width, height: height)
    }

    private func button(_ title: String, _ action: Selector, _ frame: NSRect, in view: NSView) -> NSButton {
        let control = NSButton(title: title, target: self, action: action)
        control.frame = frame
        view.addSubview(control)
        return control
    }

    private func label(_ field: NSTextField, _ frame: NSRect, _ font: NSFont, in view: NSView) {
        field.frame = frame
        field.font = font
        field.lineBreakMode = .byTruncatingTail
        view.addSubview(field)
    }

    private func buildWindow() {
        let size = rect(0, 0, 1084, 678)
        window = NSWindow(contentRect: size, styleMask: [.titled, .closable, .miniaturizable, .resizable],
                          backing: .buffered, defer: false)
        window.delegate = self
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
        window.collectionBehavior.insert(.fullScreenPrimary)
        window.appearance = NSAppearance(named: .darkAqua)
        window.backgroundColor = rgb(0x141922)
        window.titlebarAppearsTransparent = true
        window.titlebarSeparatorStyle = .none
        window.title = "天枢 Team · 环境控制台" + (version.map { " " + $0 } ?? "")
        window.contentMinSize = NSSize(width: 950, height: 560)
        window.center()
        window.setFrameAutosaveName("TeamWorkspace1")
        let root = window.contentView!
        let base = Surface(size, color: rgb(0x10151D))
        let sidebar = Surface(rect(0,0,250,678), color: rgb(0x171D27))
        sidebar.appearance = NSAppearance(named: .darkAqua)
        sidebar.autoresizingMask = [.height]
        base.addSubview(sidebar)

        func mark(_ symbol: String, _ frame: NSRect, _ parent: NSView, _ color: NSColor) -> NSImageView {
            let image = NSImageView(frame: frame)
            image.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
            image.contentTintColor = color
            image.imageScaling = .scaleProportionallyUpOrDown
            image.setAccessibilityElement(false)
            parent.addSubview(image)
            return image
        }
        let edge = Surface(rect(249,0,1,678), color: rgb(0x29313E))
        edge.autoresizingMask = [.height]
        sidebar.addSubview(edge)
        let brand = NSImageView(frame: rect(10,611,50,50))
        brand.image = Bundle.main.url(forResource: "TianshuStar", withExtension: "icns").flatMap { NSImage(contentsOf: $0) }
            ?? NSImage(systemSymbolName: "sparkle", accessibilityDescription: "天枢")
        brand.imageScaling = .scaleProportionallyUpOrDown
        brand.autoresizingMask = [.minYMargin]
        sidebar.addSubview(brand)
        let brandName = NSTextField(labelWithString: "天枢 Team")
        label(brandName, rect(62,632,140,24), .systemFont(ofSize: 18, weight: .bold), in: sidebar)
        brandName.textColor = .white
        let brandSub = NSTextField(labelWithString: "环境控制台")
        label(brandSub, rect(63,614,138,17), .systemFont(ofSize: 11, weight: .medium), in: sidebar)
        brandSub.textColor = rgb(0x96A6BC)
        search.frame = rect(15,567,220,30)
        search.focusRingType = .none
        search.placeholderString = "搜索环境、主机或命名空间"
        search.font = .systemFont(ofSize: 13)
        search.setAccessibilityLabel("搜索环境或命名空间")
        search.toolTip = "搜索环境或命名空间 (⌘F)"
        search.delegate = self
        sidebar.addSubview(search)
        for item in [brandName, brandSub, search] { item.autoresizingMask = [.minYMargin] }
        nav.frame = rect(9,61,236,494)
        nav.drawsBackground = false
        nav.hasVerticalScroller = true
        nav.autohidesScrollers = true
        nav.autoresizingMask = [.height]
        sidebar.addSubview(nav)
        nav.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(refreshNavigationHover),
            name: NSView.boundsDidChangeNotification, object: nav.contentView)
        addButton = actionButton("添加环境", "plus", .rail, #selector(addEnvironment), rect(15,14,220,34), in: sidebar)
        refreshList()

        let pane = workbench
        pane.frame = rect(250,0,834,635)
        pane.autoresizingMask = [.width,.height]
        base.addSubview(pane)
        buildTabs(in: base)
        label(name, rect(21,586,544,30), .systemFont(ofSize: 20,weight: .semibold), in: pane)
        label(detail, rect(22,564,788,18), .monospacedSystemFont(ofSize: 12,weight: .regular), in: pane)
        detail.textColor = rgb(0x96A7BC)
        detail.isSelectable = true
        for field in [name,detail] { field.autoresizingMask = [.minYMargin,.width] }
        editButton = actionButton("编辑环境", "pencil", .neutral, #selector(editEnvironment),
                                  rect(666,586,34,32), in: pane)
        connectButton = actionButton("连接", "bolt.fill", .primary, #selector(connectSelected),
                                     rect(710,586,104,32), in: pane)
        (editButton as? ConsoleButton)?.caption = ""
        editButton.toolTip = "编辑环境"
        for item in [editButton!,connectButton!] { item.autoresizingMask = [.minXMargin,.minYMargin] }

        label(heading, rect(22,529,94,22), .systemFont(ofSize: 13,weight: .semibold), in: pane)
        heading.autoresizingMask = [.minYMargin]
        heading.textColor = rgb(0xB4C2D4)
        spinner.frame = rect(105,534,13,13)
        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.isDisplayedWhenStopped = false
        spinner.autoresizingMask = [.minYMargin]
        pane.addSubview(spinner)
        label(status, rect(126,529,417,22), .systemFont(ofSize: 12,weight: .medium), in: pane)
        status.autoresizingMask = [.width,.minYMargin]
        recentButton = actionButton("历史命令", "clock.arrow.circlepath", .neutral, #selector(recentCommands(_:)),
                                    rect(573,526,107,30), in: pane)
        recentButton.autoresizingMask = [.minXMargin, .minYMargin]
        presets.frame = rect(693,526,121,30)
        presets.font = .systemFont(ofSize: 12, weight: .medium)
        presets.target = self
        presets.action = #selector(fillPreset)
        presets.toolTip = "填入查询后可编辑，按回车执行"
        presets.autoresizingMask = [.minXMargin,.minYMargin]
        pane.addSubview(presets)

        let console = Surface(rect(17,16,800,502), color: rgb(0x0D121A), radius: 11)
        console.autoresizingMask = [.width,.height]
        console.appearance = NSAppearance(named: .darkAqua)
        console.layer?.borderWidth = 1
        console.layer?.borderColor = rgb(0x293442).cgColor
        pane.addSubview(console)
        let bar = Surface(rect(0,460,800,42), color: rgb(0x1A222E))
        bar.autoresizingMask = [.width,.minYMargin]
        console.addSubview(bar)
        _ = mark("terminal",rect(15,13,16,16),bar,rgb(0x64DBC1))
        label(outputLabel, rect(39,10,410,20), .systemFont(ofSize: 12,weight: .medium), in: bar)
        outputLabel.textColor = rgb(0xE1E2F0)
        outputLabel.autoresizingMask = [.width]
        label(completionHint, outputLabel.frame, .systemFont(ofSize: 12, weight: .medium), in: bar)
        completionHint.textColor = rgb(0xC6C2EF)
        completionHint.autoresizingMask = [.width]
        completionHint.isHidden = true
        yamlButton = actionButton("YAML", "chevron.down", .neutral, #selector(yamlMenu(_:)), rect(460,7,79,28), in: bar)
        yamlButton.autoresizingMask = [.minXMargin]
        yamlButton.toolTip = "折叠、展开或跳转到 YAML 字段"
        yamlButton.isHidden = true
        output.onYAML = { [weak self] showing in
            guard let self else { return }
            self.yamlButton.isHidden = !showing
            self.yamlButton.isEnabled = self.output.yaml != nil
        }
        for (x, symbol, title, action) in [
            (548, "arrow.up.to.line", "回到输出开头", #selector(outputStart)),
            (583, "arrow.down.to.line", "跳到输出末尾", #selector(outputEnd))
        ] {
            let button = actionButton("", symbol, .console, action, rect(CGFloat(x),5,32,32), in: bar)
            button.toolTip = title
            button.setAccessibilityLabel(title)
            button.autoresizingMask = [.minXMargin]
        }
        let find = actionButton("查找", "magnifyingglass", .console, #selector(findOutput), rect(620,5,74,32), in: bar)
        find.toolTip = "查找当前输出（⇧⌘F）"
        find.autoresizingMask = [.minXMargin]
        copyButton = actionButton("复制全部", "doc.on.doc", .console, #selector(copyOutput),
                                  rect(698,5,92,32), in: bar)
        copyButton.autoresizingMask = [.minXMargin]
        label(pathLabel, rect(23,61,752,20), .monospacedSystemFont(ofSize: 12, weight: .medium), in: console)
        pathLabel.textColor = rgb(0x7ED4FF)
        pathLabel.lineBreakMode = .byTruncatingMiddle
        pathLabel.autoresizingMask = [.width]
        pathLabel.isHidden = true
        let scroll = outputScroll
        scroll.frame = rect(2,66,796,394)
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        scroll.autoresizingMask = [.width,.height]
        output.frame = rect(0,0,789,394)
        // Both AppKit defaults cap content at 10M points. Beyond that limit an
        // end jump can lay out every preceding paragraph synchronously.
        let maxHeight: CGFloat = 1e10
        output.maxSize = NSSize(width: output.maxSize.width, height: maxHeight)
        output.textContainer?.size.height = maxHeight
        output.setupColors()
        output.onFold = { [weak self] folds in self?.displayedCapture?.folds = folds }
        output.drawsBackground = false
        output.font = .monospacedSystemFont(ofSize: 13,weight: .regular)
        output.textColor = rgb(0xDBDEEB)
        output.toolTip = "点击行号旁的箭头折叠 YAML。双击复制名称，拖动选择多行。"
        output.didCopy = { [weak self] in self?.focusCommandInput() }
        output.usesFindBar = true
        output.isIncrementalSearchingEnabled = true
        output.isEditable = false
        output.isSelectable = true
        output.isVerticallyResizable = true
        output.autoresizingMask = [.width]
        output.isAutomaticLinkDetectionEnabled = false
        output.textContainer?.widthTracksTextView = true
        output.textContainerInset = NSSize(width: 16,height: 15)
        scroll.documentView = output
        console.addSubview(scroll)
        output.installStrip(in: scroll)
        startPanel.frame = rect(174,181,452,174)
        startPanel.autoresizingMask = [.minXMargin,.maxXMargin,.minYMargin,.maxYMargin]
        startPanel.isHidden = true
        console.addSubview(startPanel)
        let hero = NSImageView(frame: rect(195,112,62,62))
        hero.image = brand.image
        hero.imageScaling = .scaleProportionallyUpOrDown
        hero.setAccessibilityElement(false)
        startPanel.addSubview(hero)
        label(startTitle, rect(0,78,452,26), .systemFont(ofSize: 17, weight: .semibold), in: startPanel)
        startTitle.alignment = .center
        startTitle.textColor = rgb(0xDFE8F1)
        label(startHint, rect(0,49,452,21), .systemFont(ofSize: 13), in: startPanel)
        startHint.alignment = .center
        startHint.textColor = rgb(0x97A7BB)
        _ = actionButton("搜索环境   ⌘F", "magnifyingglass", .neutral, #selector(focusEnvironmentSearch), rect(81,0,139,32), in: startPanel)
        _ = actionButton("添加环境", "plus", .neutral, #selector(addEnvironment), rect(232,0,139,32), in: startPanel)
        composer.frame = rect(10,10,780,47)
        composer.wantsLayer = true
        composer.layer?.backgroundColor = rgb(0x1B2532).cgColor
        composer.layer?.borderColor = rgb(0x334256).cgColor
        composer.layer?.borderWidth = 1
        composer.layer?.cornerRadius = 8
        composer.autoresizingMask = [.width]
        console.addSubview(composer)
        modeControl.frame = rect(8,10,95,27)
        modeControl.addItems(withTitles: ["kubectl", "Shell"])
        modeControl.font = .monospacedSystemFont(ofSize: 12, weight: .semibold)
        modeControl.target = self
        modeControl.action = #selector(switchInputMode)
        modeControl.setAccessibilityLabel("命令模式")
        modeControl.toolTip = "kubectl 使用所选集群和命名空间；Shell 在当前 SSH 主机执行。"
        composer.addSubview(modeControl)
        command.frame = rect(118,12,558,23)
        command.font = .monospacedSystemFont(ofSize: 13,weight: .regular)
        command.isBordered = false
        command.drawsBackground = false
        command.textColor = rgb(0xEFF0F8)
        command.focusRingType = .none
        commandEditor.isFieldEditor = true
        commandEditor.isRichText = false
        commandEditor.allowsUndo = false
        command.cell?.allowsUndo = false
        command.delegate = self
        command.toolTip = "Tab 补全，⇧Tab 切换焦点；⌃U 删除到行首，⌃K 删除到行尾；↑ / ↓ 翻历史，⌘Z 撤销，⇧⌘Z 重做。"
        command.cell?.sendsActionOnEndEditing = false
        command.setAccessibilityLabel("命令参数")
        command.autoresizingMask = [.width]
        composer.addSubview(command)
        runButton = actionButton("执行", "play.fill", .run, #selector(runCommand), rect(695,7,77,33), in: composer)
        runButton.autoresizingMask = [.minXMargin]
        base.frame.size = root.bounds.size
        base.autoresizingMask = [.width,.height]
        root.addSubview(base)
    }

    private func actionButton(_ title: String, _ symbol: String, _ look: ConsoleButton.Look,
                              _ action: Selector, _ frame: NSRect, in parent: NSView) -> ConsoleButton {
        let b = ConsoleButton(title: title, target: self, action: action)
        b.look = look
        b.symbol = symbol
        b.isBordered = false
        b.frame = frame
        b.font = .systemFont(ofSize: look == .navigation ? 12.5 : 12,weight: look == .navigation ? .medium : .semibold)
        b.setAccessibilityLabel(title)
        parent.addSubview(b)
        return b
    }

    @objc func adjustTextSize(_ item: NSMenuItem) {
        let step = CGFloat(item.tag)
        if let session = NSApp.keyWindow?.delegate as? SessionTerminal {
            session.adjustFont(step: step)
            return
        }
        guard NSApp.keyWindow === window else { return }
        if let tab = frontTab { tab.session.adjustFont(step: step); return }
        let size = step == 0 ? 13 : min(28, max(8, (command.font?.pointSize ?? 13) + step))
        let font = NSFont.monospacedSystemFont(ofSize: size, weight: .regular)
        output.font = font
        output.redrawStrip()
        command.font = font
        commandEditor.font = font
        let height = max(23, ceil(command.cell?.cellSize.height ?? size + 4))
        command.frame.size.height = height
        command.frame.origin.y = floor((composer.bounds.height - height) / 2)
    }

    @objc func focusEnvironmentSearch() {
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(search)
        search.selectText(nil)
    }

    func windowWillReturnFieldEditor(_ sender: NSWindow, to client: Any?) -> Any? {
        (client as? NSTextField) === command ? commandEditor : nil
    }

    func control(_ control: NSControl, textView editor: NSTextView, doCommandBy selector: Selector) -> Bool {
        if control === search, !editor.hasMarkedText(), selector == #selector(NSResponder.insertNewline(_:)),
           let first = navButtons.first, !search.stringValue.isEmpty {
            choose(first.tag, connect: true)
            return true
        }
        guard control === command, !editor.hasMarkedText() else { return false }
        if selector == #selector(NSResponder.insertNewline(_:)) {
            runCommand()
            return true
        }
        if selector == #selector(NSResponder.insertTab(_:)) {
            completeInput(editor)
            return true
        }
        let older = selector == #selector(NSResponder.moveUp(_:))
        guard older || selector == #selector(NSResponder.moveDown(_:)) else { return false }
        resetCompletion()
        if let value = history[inputContext, default: CommandHistory()].recall(older: older, input: editor.string) {
            command.stringValue = value
            editor.string = value
            editor.setSelectedRange(NSRange(location: (value as NSString).length, length: 0))
            commandEditor.resetEditingHistory()
        }
        return true
    }

    private func resetCompletion() {
        completionID = nil
        hintID = nil
        completionHint.isHidden = true
        outputLabel.isHidden = false
    }

    private func showCompletionHint(_ text: String) {
        let id = UUID()
        hintID = id
        completionHint.stringValue = text
        outputLabel.isHidden = true
        completionHint.isHidden = false
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { [weak self] in
            guard let self, self.hintID == id else { return }
            self.completionHint.isHidden = true
            self.outputLabel.isHidden = false
        }
    }

    private func completeInput(_ editor: NSTextView) {
        guard let token = CompletionToken(editor) else {
            showCompletionHint("请把光标放在要补全的命令或参数上")
            return
        }
        let profile = inputProfile
        if !verified {
            offer(TerminalCompletion.offline(token, profile: profile), for: token)
            return
        }
        guard completionID == nil else { return }
        let id = UUID()
        completionID = id
        let directory = shellDirectory
        showCompletionHint("正在获取补全候选…")
        async({
            try TerminalCompletion.remote(token, profile: profile, directory: directory)
        }) { answer in
            guard self.completionID == id else { return }
            self.resetCompletion()
            guard self.window.firstResponder === editor, editor.string == token.input,
                  editor.selectedRange() == token.caret, !editor.hasMarkedText() else { return }
            switch answer {
            case .success(let options): self.offer(options, for: token)
            case .failure: self.showCompletionHint("补全查询失败，请检查当前环境的连接")
            }
        }
    }

    private func offer(_ choices: CompletionChoices, for token: CompletionToken) {
        let matches = Set(choices.words.filter { $0.hasPrefix(token.prefix) && !$0.isEmpty && $0.rangeOfCharacter(from: .controlCharacters) == nil }).sorted()
        guard let first = matches.first else {
            showCompletionHint("没有匹配的补全项")
            return
        }
        resetCompletion()
        if matches.count == 1 {
            let atEnd = NSMaxRange(token.range) == token.input.utf16.count
            commandEditor.insertText(CompletionToken.escaped(first) + (atEnd && !choices.noSpace && !first.hasSuffix("/") ? " " : ""), replacementRange: token.range)
            return
        }
        let shared = matches.dropFirst().reduce(first) { $0.commonPrefix(with: $1) }
        if shared.count > token.prefix.count {
            commandEditor.insertText(CompletionToken.escaped(shared), replacementRange: token.range)
            showCompletionHint("有 \\(matches.count) 个匹配项，再按 Tab 选择")
            return
        }
        let menu = NSMenu()
        for word in matches.prefix(50) {
            let item = menu.addItem(withTitle: word, action: #selector(selectCompletion(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = token
            item.tag = choices.noSpace ? 1 : 0
        }
        if matches.count > 50 {
            menu.addItem(.separator())
            menu.addItem(withTitle: "前 50 项 · 继续输入可缩小范围", action: nil, keyEquivalent: "")
        }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: command.bounds.maxY), in: command)
    }

    @objc private func selectCompletion(_ item: NSMenuItem) {
        guard let token = item.representedObject as? CompletionToken,
              command.currentEditor() === commandEditor, commandEditor.string == token.input,
              commandEditor.selectedRange() == token.caret else { return }
        let atEnd = NSMaxRange(token.range) == token.input.utf16.count
        commandEditor.insertText(CompletionToken.escaped(item.title) + (atEnd && item.tag == 0 && !item.title.hasSuffix("/") ? " " : ""), replacementRange: token.range)
    }

    func controlTextDidEndEditing(_ notification: Notification) {
        if notification.object as? NSTextField === command { resetCompletion() }
    }

    func controlTextDidChange(_ notification: Notification) {
        if notification.object as? NSSearchField === search { refreshList() }
        if notification.object as? NSTextField === command {
            resetCompletion()
            history[inputContext]?.stopBrowsing()
        }
    }

    @objc private func refreshNavigationHover(_ notification: Notification) {
        (nav.documentView as? FlippedList)?.refreshHover()
    }

    func windowDidBecomeKey(_ notification: Notification) { refreshNavigationHover(notification) }
    func windowDidResignKey(_ notification: Notification) { refreshNavigationHover(notification) }

    private func refreshList() {
        let all = custom
        let term = search.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let matches = all.indices.filter { index in
            let p = all[index]
            let keys = [p.name, groupName(index), p.namespace, p.kubeconfig, p.host]
            return term.isEmpty || keys.contains { $0.localizedCaseInsensitiveContains(term) }
        }
        let doc = FlippedList(frame: rect(0, 0, 220, 48))
        var y: CGFloat = 0
        var lastGroup: String?
        if term.isEmpty {
            doc.onMove = { [weak self] item, index in self?.moveSidebar(item, to: index) }
        }
        let byName = Dictionary(matches.map { (all[$0].name, $0) }, uniquingKeysWith: { first, _ in first })
        let ordered = groupNames.flatMap { group in sidebarNames(group).compactMap { byName[$0] } }
        navButtons = ordered.compactMap { index -> NSButton? in
            let p = all[index]
            let group = groupName(index)
            if group != lastGroup {
                if lastGroup != nil { y += 8 }
                let header = GroupHeadingButton(title: group, target: self, action: #selector(openGroupMenu(_:)))
                let collapsed = term.isEmpty && folded.contains(group)
                let toggle = NSButton(image: NSImage(systemSymbolName: collapsed ? "chevron.right" : "chevron.down", accessibilityDescription: nil)!,
                                      target: self, action: #selector(foldGroup(_:)))
                toggle.isBordered = false
                toggle.frame = rect(2, y, 23, 24)
                toggle.contentTintColor = rgb(0x99B0C8)
                toggle.tag = index
                toggle.isEnabled = term.isEmpty
                toggle.setAccessibilityLabel((collapsed ? "展开" : "折叠") + group)
                doc.addSubview(toggle)
                header.frame = rect(27, y, 187, 24)
                header.isBordered = false
                header.alignment = .left
                header.font = .systemFont(ofSize: 11, weight: .semibold)
                header.contentTintColor = rgb(0x92A4BC)
                header.setAccessibilityLabel(group + "，分组操作")
                let key = SidebarItem(scope: nil, name: group)
                header.sidebarItem = key
                let menu = NSMenu()
                if term.isEmpty { addSortItems(to: menu, for: key) }
                if menu.numberOfItems > 0 { menu.addItem(.separator()) }
                let rename = menu.addItem(withTitle: "重命名分组…", action: #selector(renameGroup(_:)), keyEquivalent: "")
                rename.target = self
                rename.representedObject = group
                header.menu = menu
                header.toolTip = term.isEmpty ? "拖动调整分组顺序，点击或右键打开菜单" : "清空搜索后可拖动排序"
                doc.addSubview(header)
                y += 26
                lastGroup = group
            }
            if term.isEmpty && folded.contains(group) { return nil }
            let symbol = p.kubectl ? "square.3.layers.3d" : "terminal"
            let control = actionButton(p.name, symbol, .navigation, #selector(clickProfile(_:)),
                rect(3,y,217,31), in: doc)
            control.tag = index
            let key = SidebarItem(scope: group, name: p.name)
            control.sidebarItem = key
            let menu = NSMenu()
            if term.isEmpty { addSortItems(to: menu, for: key) }
            if menu.numberOfItems > 0 { menu.addItem(.separator()) }
            let move = menu.addItem(withTitle: "移动到分组…", action: #selector(moveGroup(_:)), keyEquivalent: "")
            move.target = self
            move.tag = index
            let remove = menu.addItem(withTitle: "删除环境…", action: #selector(deleteEnvironment(_:)), keyEquivalent: "")
            remove.target = self
            remove.tag = index
            if menu.numberOfItems > 0 { control.menu = menu }
            control.setButtonType(.pushOnPushOff)
            control.toolTip = p.name + " · " + p.detail + " · " + p.host
            control.toolTip = (control.toolTip ?? "") + (term.isEmpty ? " · 拖动调整组内顺序" : " · 清空搜索后可拖动排序")
            control.state = (frontTab.map { p == $0.profile } ?? (index == current)) ? .on : .off
            control.isEnabled = !busy
            y += 32
            return control
        }
        if matches.isEmpty {
            label(NSTextField(labelWithString: custom.isEmpty ? "暂未添加环境" : "没有匹配的环境"), rect(12,12,180,22),
                  .systemFont(ofSize: 13), in: doc)
        }
        doc.frame.size.height = max(48,y + 4)
        nav.documentView = doc
        doc.refreshHover()
    }

    private func groupName(_ index: Int) -> String {
        profiles[index].group ?? "自定义环境"
    }

    @objc private func yamlMenu(_ sender: NSButton) {
        guard let index = output.yaml else { return }
        let menu = NSMenu()
        func add(_ title: String, _ tag: Int) {
            let item = menu.addItem(withTitle: title, action: #selector(yamlAction(_:)), keyEquivalent: "")
            item.target = self
            item.tag = tag
        }
        add("折叠顶层字段", -1)
        add("全部展开", -2)
        var i = 0, count = 0
        while i < index.rows.count && count < 15 && i < 100000 {
            if index.rows[i].end > i+1 {
                if count == 0 { menu.addItem(.separator()) }
                add("跳到 " + output.fieldName(i), i)
                count += 1
            }
            i = max(i+1,index.rows[i].end)
        }
        menu.popUp(positioning: nil, at: NSPoint(x: 0,y: sender.bounds.height+3), in: sender)
    }

    @objc private func yamlAction(_ item: NSMenuItem) {
        guard let index = output.yaml else { return }
        if item.tag == -1 { output.setFolds(index.roots()) }
        else if item.tag == -2 { output.setFolds([]) }
        else if index.rows.indices.contains(item.tag) {
            if !output.foldedLines.isEmpty { output.setFolds([]) }
            let range = NSRange(location: index.rows[item.tag].start, length: 1)
            output.scrollRangeToVisible(range)
            output.showFindIndicator(for: range)
        }
    }

    @objc private func outputStart() {
        output.scrollRangeToVisible(NSRange(location: 0, length: 0))
    }

    @objc private func outputEnd() {
        output.scrollRangeToVisible(NSRange(location: output.textStorage?.length ?? 0, length: 0))
    }

    @objc func findOutput() {
        if selectedSlot != 0 { selectSlot(0) }
        guard (output.textStorage?.length ?? 0) > 0 else { return }
        window.makeKeyAndOrderFront(nil)
        if !output.foldedLines.isEmpty { output.setFolds([]) }
        window.makeFirstResponder(output)
        let item = NSMenuItem()
        item.tag = NSTextFinder.Action.showFindInterface.rawValue
        output.performTextFinderAction(item)
    }

    @objc private func recentCommands(_ sender: NSButton) {
        let menu = NSMenu()
        for value in (history[inputContext]?.entries ?? []).reversed() {
            let title = String(value.prefix(84)) + (value.count > 84 ? "…" : "")
            let item = menu.addItem(withTitle: title, action: #selector(reuseCommand(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = value
            item.toolTip = value
        }
        menu.popUp(positioning: nil, at: .zero, in: sender)
    }

    @objc private func reuseCommand(_ item: NSMenuItem) {
        guard let value = item.representedObject as? String else { return }
        history[inputContext]?.stopBrowsing()
        commandEditor.resetEditingHistory()
        command.stringValue = value
        focusCommandInput()
        commandEditor.setSelectedRange(NSRange(location: (value as NSString).length, length: 0))
    }

    @objc private func fillPreset() {
        guard let value = presets.selectedItem?.representedObject as? String else { return }
        history[inputContext]?.stopBrowsing()
        commandEditor.resetEditingHistory()
        command.stringValue = value
        presets.selectItem(at: 0)
        window.makeFirstResponder(command)
    }

    private func focusCommandInput() {
        guard selectedSlot == 0, command.isEnabled, window.firstResponder !== commandEditor,
              window.makeFirstResponder(command), command.currentEditor() === commandEditor else { return }
        commandEditor.setSelectedRange(NSRange(location: (commandEditor.string as NSString).length, length: 0))
    }

    @objc private func copyOutput() {
        // Restore input focus on the click, before a potentially large asynchronous copy.
        focusCommandInput()
        let board = NSPasteboard.general
        if let capture = displayedCapture {
            let originalCount = board.changeCount
            async({ try capture.fullText() }) { result in
                guard board.changeCount == originalCount else { return }
                switch result {
                case .success(let text):
                    board.clearContents()
                    let copied = board.setString(text, forType: .string)
                    self.showCompletionHint(copied ? "已复制完整命令和输出" : "剪贴板写入失败")
                case .failure:
                    self.showCompletionHint("读取完整输出失败，未复制")
                }
            }
        } else if copyButton.isEnabled {
            board.clearContents()
            board.setString(output.unabridgedText, forType: .string)
        }
    }

    private func displayOutput(_ value: String, capture: CommandCapture? = nil, continuing: Bool = false) {
        if loadingOutput == nil { displayedCapture?.position = output.readingPosition }
        outputReader.cancelAllOperations()
        loadingOutput = nil
        displayedCapture = capture
        copyButton.isEnabled = !value.isEmpty
        startPanel.isHidden = !value.isEmpty
        if continuing { capture?.position = output.readingPosition }
        if value.isEmpty {
            let profile = profiles[current]
            if profile.isWorkbench {
                startTitle.stringValue = verified ? "已连接到 " + profile.name : "连接到 " + profile.name
                startHint.stringValue = "点击「连接」开始查询，或用 ⌘T 打开独立 SSH 终端。"
            } else {
                startTitle.stringValue = "添加第一个环境"
                startHint.stringValue = "填写个人 SSH 别名，即可在工作台和命令行使用同一环境。"
            }
            output.show("", placeholder: true)
            return
        }
        guard let capture, capture.needsFullRead else {
            output.show(value, at: capture?.position ?? OutputPosition(), folds: capture?.folds ?? [],
                        streaming: commands[current] != nil)
            return
        }

        // Keep the live text on screen until the file is decoded. Never let a late
        // read replace another environment, a newer command or a diagnostic.
        let request = UUID()
        loadingOutput = request
        if !continuing { output.show("正在读取完整输出…", placeholder: true) }
        // A timeout warning is appended to the preview by the workbench, outside the file.
        let notice = String(decoding: value.utf8.dropFirst(capture.preview.utf8.count), as: UTF8.self)
        outputReader.addOperation { [weak self, weak capture] in
            guard let capture else { return }
            let result = Result { try capture.fullText() + notice }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.loadingOutput == request, self.displayedCapture === capture else { return }
                self.loadingOutput = nil
                let position = continuing ? self.output.readingPosition : capture.position
                switch result {
                case .success(let text): self.output.show(text, at: position, folds: capture.folds)
                case .failure: self.output.show(value + "\n… 完整输出读取失败，仅显示开头。")
                }
            }
        }
    }

    private func choose(_ index: Int, connect: Bool, saveDraft: Bool = true) {
        guard !busy && profiles.indices.contains(index) else { return }
        if selectedSlot != 0 { selectSlot(0) }
        inspection?.cancel()
        inspection = nil
        resetCompletion()
        if saveDraft {
            drafts[inputContext] = command.stringValue
            history[inputContext]?.stopBrowsing()
        }
        commandEditor.resetEditingHistory()
        current = index
        let p = profiles[index]
        composer.isHidden = !p.isWorkbench
        recentButton.isHidden = composer.isHidden
        name.stringValue = p.name
        detail.stringValue = p.detail + (p.host.isEmpty ? "" : "   ·   " + p.host)
        detail.toolTip = detail.stringValue
        configureInput()
        connectButton.isHidden = !p.isWorkbench
        editButton.isHidden = !p.isWorkbench
        connectButton.setAccessibilityLabel(connectButton.title)
        outputLabel.stringValue = "输出 · " + p.name + (commandSummary[index].map { " · " + $0 } ?? "")
        verified = commands[index] != nil
        displayOutput(results[index] ?? "", capture: captures[index])
        status.stringValue = p.isWorkbench ? "等待连接" : "等待添加环境"
        status.textColor = .secondaryLabelColor
        for b in navButtons { b.state = b.tag == current ? .on : .off }
        setBusy(false)
        if !running.contains(index), connect { connectEnvironment() }
    }

    private func updatePath() {
        let directory = shellDirectory
        pathLabel.isHidden = directory == nil
        let path = directory?.path ?? "~"
        pathLabel.stringValue = "当前目录  " + path.components(separatedBy: .controlCharacters).joined(separator: "�")
        pathLabel.toolTip = path
        let bottom: CGFloat = directory == nil ? 66 : 85
        var frame = outputScroll.frame
        frame.size.height = frame.maxY - bottom
        frame.origin.y = bottom
        outputScroll.frame = frame
    }

    private func configureInput() {
        updatePath()
        let p = inputProfile
        modeControl.selectItem(withTitle: p.kubectl ? "kubectl" : "Shell")
        command.placeholderString = p.kubectl ? "get pods -o wide" : "ls -lah"
        command.stringValue = drafts[inputContext] ?? ""
        presets.removeAllItems()
        presets.addItem(withTitle: "常用查询")
        let queries = p.kubectl ? [("Pod 列表", "get pods -o wide"), ("Ingress 路由", "get ingress"),
                                  ("部署列表", "get deployments")] : [("目录内容", "ls -lah"), ("当前目录", "pwd"), ("主机名", "hostname")]
        for (title, args) in queries {
            presets.addItem(withTitle: title)
            presets.lastItem?.representedObject = args
        }
        recentButton.isEnabled = history[inputContext]?.entries.isEmpty == false
        for view in [presets, modeControl, command, runButton!] { view.isHidden = !p.isWorkbench }
    }

    @objc private func switchInputMode() {
        guard profiles[current].kubectl, !busy, !running.contains(current) else { return }
        let shell = modeControl.indexOfSelectedItem == 1
        guard shell != inputContext.shell else { return }
        drafts[inputContext] = command.stringValue
        history[inputContext]?.stopBrowsing()
        commandEditor.resetEditingHistory()
        resetCompletion()
        if shell { shellEnvironments.insert(current) } else { shellEnvironments.remove(current) }
        configureInput()
        window.makeFirstResponder(command)
    }

    @objc private func clickProfile(_ button: NSButton) { choose(button.tag, connect: true) }

    private func setBusy(_ value: Bool) {
        busy = value
        addTabButton?.isEnabled = !value && (frontTab?.profile ?? profiles[current]).isWorkbench
        navButtons.forEach { $0.isEnabled = !value }
        let executing = running.contains(current)
        let checking = inspection != nil
        let cancellable = checking || commands[current] != nil
        if profiles[current].isWorkbench {
            connectButton.title = checking ? (verified ? "取消检查" : "取消连接") : (cancellable ? "取消执行" : (verified ? "重新连接" : "连接"))
            connectButton.setAccessibilityLabel(connectButton.title)
            (connectButton as? ConsoleButton)?.symbol = cancellable ? "stop.circle" : (verified ? "arrow.clockwise" : "bolt.fill")
            connectButton.toolTip = cancellable ? "停止本次等待，已在远端执行的操作不会回滚" : nil
        } else {
            (connectButton as? ConsoleButton)?.symbol = "bolt.fill"
            connectButton.toolTip = nil
        }
        connectButton.isEnabled = !value && (!executing || cancellable)
        editButton.isEnabled = !value && !executing && !checking
        addButton.isEnabled = !value && !executing && !checking
        runButton.isEnabled = verified && !value && !executing
        command.isEnabled = !value
        modeControl.isEnabled = profiles[current].kubectl && !value && !executing
        presets.isEnabled = !value && !executing
        recentButton.isEnabled = !value && !executing && history[inputContext]?.entries.isEmpty == false
        if !value {
            progressTimer?.invalidate()
            if let job = commands[current] { showElapsed(job.phase, since: job.started, job: job) }
            else if executing { status.stringValue = "编辑终端已打开" }
            if let job = inspection {
                let connecting = "正在连接 " + profiles[current].host
                showElapsed(verified ? "SSH 已连接 · 后台检查中" : connecting, since: job.started)
            }
        }
        if value || executing || checking { spinner.startAnimation(nil) } else { spinner.stopAnimation(nil) }
    }

    private func async<T>(_ operation: @escaping () throws -> T, _ complete: @escaping (Result<T, Error>) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Result(catching: operation)
            DispatchQueue.main.async { complete(result) }
        }
    }

    private func failure(_ error: Error) {
        status.stringValue = "操作失败"
        status.textColor = .systemRed
        outputLabel.stringValue = "诊断 · " + profiles[current].name
        displayOutput(error.localizedDescription)
        setBusy(false)
    }

    private func showElapsed(_ message: String, since start: TimeInterval, job: SessionJob? = nil) {
        progressTimer?.invalidate()
        status.stringValue = message
        progressTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] timer in
            guard let self else { timer.invalidate(); return }
            let seconds = ProcessInfo.processInfo.systemUptime - start
            self.status.stringValue = (job?.phase ?? message) + String(format: "  %.1f 秒", seconds)
        }
    }

    @objc private func connectSelected() {
        guard !busy, profiles[current].isWorkbench else { return }
        if let job = inspection {
            inspection = nil
            job.cancel()
            status.stringValue = verified ? "检查已取消 · 可执行命令" : "已取消连接等待"
        } else if let job = commands.removeValue(forKey: current) {
            job.cancel()
            running.remove(current)
            commandSummary[current] = "已取消"
            outputLabel.stringValue = "输出 · " + profiles[current].name + " · 已取消"
            status.stringValue = "已停止等待 · 远端操作可能仍在执行"
        } else {
            connectEnvironment()
            return
        }
        status.textColor = .secondaryLabelColor
        setBusy(false)
        focusCommandInput()
    }

    private func connectEnvironment() {
        let profile = inputProfile
        guard profile.isWorkbench else { return }
        let job = SessionJob()
        inspection = job
        verified = false
        setBusy(false)
        async({
            try profile.commandHost.capture(profile.probe, job: job, deadline: 18, onChunk: { _ in })
        }) { result in
            guard self.inspection === job else { return }
            self.inspection = nil
            switch result {
            case .failure(let error):
                self.failure(error)
            case .success(let answer):
                self.verified = !job.cancelled && answer.status == 0
                self.status.stringValue = self.verified ? (profile.kubectl ? "已读取上下文" : "SSH 已连接") : "连接检查未通过"
                self.status.textColor = self.verified ? rgb(0x60DAB5) : .systemOrange
                if !self.verified || self.results[self.current] == nil {
                    let note = self.verified ? "" : "\n请核对 SSH 别名、主机指纹和个人认证。工作台仅使用非交互认证。"
                    self.displayOutput(answer.preview + note)
                    self.outputLabel.stringValue = "环境检查 · " + profile.name
                }
                self.setBusy(false)
                self.focusCommandInput()
            }
        }
    }
    private func openEditor(_ request: String, tool: String, profile: EnvironmentProfile, index: Int) {
        let id = UUID()
        let title = profile.name + " · " + tool
        let remote = shellDirectory?.prepare(request) ?? request
        let session = SessionTerminal(arguments: profile.commandHost.interactiveArguments + [remote],
                                      title: title, endedTitle: title + " · 已结束")
        editors[id] = session
        editorIndexes[id] = index
        let commandLine = "$ " + request + "\n"
        func update(_ message: String) {
            guard let index = editorIndexes[id] else { return }
            captures[index] = nil
            results[index] = commandLine + message
            commandSummary[index] = message
            if current == index {
                outputLabel.stringValue = "输出 · " + profiles[index].name
                displayOutput(results[index] ?? "")
                status.stringValue = message
                setBusy(false)
            }
        }
        func finish(_ message: String) {
            guard let index = editorIndexes[id], running.remove(index) != nil else { return }
            update(message)
            editorIndexes[id] = nil
        }
        session.onExit = { [weak session] code in
            session?.onExit = nil
            finish(code.map { "编辑命令已结束 · 退出码 " + String($0) } ?? "编辑进程已结束")
        }
        session.onClose = { [weak self, weak session] in
            if session?.onExit != nil {
                session?.onExit = nil
                finish("编辑终端已关闭")
            }
            self?.editors[id] = nil
        }
        update("编辑终端已打开")
        session.start()
        if !session.active && session.onExit != nil {
            session.onExit = nil
            finish("编辑终端启动失败")
        }
    }

    @objc private func runCommand() {
        guard !busy && verified else { return }
        let value = command.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return }
        let profile = inputProfile
        let request = profile.prefix + value
        let index = current
        guard running.insert(index).inserted else { return }
        inspection?.cancel()
        inspection = nil
        history[inputContext, default: CommandHistory()].record(value)
        focusCommandInput()
        if let editor = profile.editorCommand(value) {
            openEditor(request, tool: editor, profile: profile, index: index)
            return
        }
        let job = SessionJob(trackStart: profile.kubectl, directory: shellDirectory)
        let host = profile.commandHost
        let started = job.started
        commands[index] = job
        captures[index] = nil
        results[index] = "$ " + request + "\n"
        commandSummary[index] = "执行中"
        outputLabel.stringValue = "输出 · " + profile.name + " · 执行中"
        displayOutput(results[index] ?? "")
        status.stringValue = "命令执行中…"
        status.textColor = .secondaryLabelColor
        setBusy(false)
        async({
            try host.capture(request, job: job) { chunk in
                DispatchQueue.main.async {
                    guard let index = self.commands.first(where: { $0.value === job })?.key else { return }
                    self.results[index, default: ""].append(chunk)
                    if self.current == index { self.output.appendOutput(chunk) }
                }
            }
        }) { result in
            guard let index = self.commands.first(where: { $0.value === job })?.key else { return }
            self.commands[index] = nil
            self.running.remove(index)
            let elapsed = String(format: "%.2f s", ProcessInfo.processInfo.systemUptime - started)
            let summary: String
            let connected: Bool
            switch result {
            case .success(let answer):
                self.captures[index] = answer
                if !job.cancelled, answer.status != 255, let directory = answer.directory {
                    self.directories[index] = directory
                    if self.current == index {
                        self.resetCompletion()
                        self.updatePath()
                    }
                }
                self.results[index] = answer.preview
                summary = job.cancelled ? "命令等待超时 · " + elapsed : (answer.status == 0 ? "执行完成" : "命令退出码 \(answer.status)") + " · " + elapsed
                connected = answer.status != 255 && !job.cancelled
                if job.cancelled {
                    self.results[index, default: ""] += "\n等待超时，远端命令可能仍在执行。未自动重发，请先核对结果。"
                }
            case .failure(let error):
                self.captures[index] = nil
                self.results[index] = "$ " + request + "\n" + error.localizedDescription
                summary = "执行失败 · " + elapsed
                connected = false
            }
            self.commandSummary[index] = summary
            guard index == self.current else { return }
            self.verified = connected
            self.displayOutput(self.results[index] ?? "", capture: self.captures[index], continuing: true)
            self.outputLabel.stringValue = "输出 · " + self.profiles[index].name + " · " + summary
            self.status.stringValue = connected ? "SSH 已连接" : "连接需要检查"
            self.status.textColor = connected ? adaptive(0x24734F,0x76CFA5) : .systemOrange
            self.setBusy(false)
        }
    }

    private var groupNames: [String] {
        sidebarOrder.ordered(custom.indices.map(groupName), in: nil)
    }

    private func sidebarNames(_ scope: String?) -> [String] {
        guard let scope else { return groupNames }
        return sidebarOrder.ordered(custom.indices.filter { groupName($0) == scope }.map { profiles[$0].name }, in: scope)
    }

    private func addSortItems(to menu: NSMenu, for key: SidebarItem) {
        let names = sidebarNames(key.scope)
        guard let i = names.firstIndex(of: key.name) else { return }
        func add(_ title: String, _ position: Int) {
            let option = menu.addItem(withTitle: title, action: #selector(sortSidebar(_:)), keyEquivalent: "")
            option.target = self
            option.representedObject = key
            option.tag = position
        }
        if i > 0 { add("置顶", 0); add("上移", i - 1) }
        if i + 1 < names.count { add("下移", i + 1); add("置底", names.count - 1) }
        if !sidebarOrder[key.scope].isEmpty {
            add(key.scope == nil ? "恢复默认分组顺序" : "恢复本组默认顺序", -1)
        }
    }

    @objc private func sortSidebar(_ sender: NSMenuItem) {
        guard let key = sender.representedObject as? SidebarItem else { return }
        moveSidebar(key, to: sender.tag)
    }

    private func moveSidebar(_ item: SidebarItem, to index: Int) {
        guard search.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        var names = sidebarNames(item.scope)
        guard let from = names.firstIndex(of: item.name), from != index else { return }
        if index == -1 { names.removeAll() }
        else {
            guard names.indices.contains(index) else { return }
            names.remove(at: from)
            names.insert(item.name, at: index)
        }
        sidebarOrder[item.scope] = names
        sidebarOrder.save()
        let offset = nav.contentView.bounds.origin
        refreshList()
        nav.contentView.scroll(to: offset)
        nav.reflectScrolledClipView(nav.contentView)
        if let row = nav.documentView?.subviews.first(where: { ($0 as? SidebarButton)?.sidebarItem == item }) {
            row.scrollToVisible(row.bounds)
        }
    }

    private func groupField(_ value: String) -> NSComboBox {
        let field = NSComboBox(frame: rect(0,0,283,26))
        let groups = groupNames
        field.addItems(withObjectValues: groups.contains("自定义环境") ? groups : groups + ["自定义环境"])
        field.stringValue = value
        field.placeholderString = "选择已有分组，或输入新名称"
        field.setAccessibilityLabel("分组")
        return field
    }

    private func pollProfiles() {
        guard !busy, inspection == nil, NSApp.modalWindow == nil,
              let data = try? Data(contentsOf: profileFile) else { return }
        guard data != profileBytes else { pendingBytes = nil; return }
        // Debounce partial writes. Failed reads leave the last good list intact.
        guard pendingBytes == data else { pendingBytes = data; return }
        do {
            let next = try EnvironmentProfile.decode(data)
            if next != custom, try !applyProfiles(next) { return }
        } catch {
            showCompletionHint("环境配置无效，已保留原列表")
        }
        profileBytes = data
        pendingBytes = nil
    }

    // Keep callbacks, command history and drafts attached to the same target.
    // Wait for work on a removed/replaced target rather than cancel it.
    private func applyProfiles(_ updated: [EnvironmentProfile], editedIndex: Int? = nil,
                               persist: () throws -> Void = {}) throws -> Bool {
        try EnvironmentProfile.validate(updated)
        let next = EnvironmentProfile.expanded(updated)
        let map = EnvironmentProfile.indexMap(from: profiles, to: next, editedIndex: editedIndex)
        guard running.allSatisfy({ map[$0] != nil }) else { return false }
        try persist()
        var renamed: [String: String] = [:]
        for i in profiles.indices {
            guard let j = (i == editedIndex ? editedIndex : map[i]), next.indices.contains(j),
                  profiles[i].name != next[j].name else { continue }
            renamed[profiles[i].name] = next[j].name
        }
        let active = profiles[current]
        let kept = map[current]
        let offset = nav.contentView.bounds.origin
        func remap<T>(_ source: [Int: T]) -> [Int: T] {
            var result: [Int: T] = [:]
            for (i, value) in source { if let j = map[i] { result[j] = value } }
            return result
        }
        func inputs<T>(_ source: [InputContext: T]) -> [InputContext: T] {
            var result: [InputContext: T] = [:]
            for (key, value) in source {
                if let j = map[key.environment] { result[InputContext(environment: j, shell: key.shell)] = value }
            }
            return result
        }
        drafts = inputs(drafts)
        history = inputs(history)
        captures = remap(captures)
        results = remap(results)
        commandSummary = remap(commandSummary)
        directories = remap(directories)
        shellEnvironments = Set(shellEnvironments.compactMap { map[$0] })
        running = Set(running.compactMap { map[$0] })
        commands = remap(commands)
        editorIndexes = editorIndexes.compactMapValues { map[$0] }
        custom = updated
        profiles = next
        // Keep explicit order across profile edits. New entries follow the saved ones.
        if !sidebarOrder.groups.isEmpty { sidebarOrder.groups = groupNames }
        for scope in Array(sidebarOrder.rows.keys) {
            sidebarOrder[scope] = sidebarOrder[scope].map { renamed[$0] ?? $0 }
            sidebarOrder[scope] = sidebarNames(scope)
        }
        if sidebarOrder != SidebarOrder.load() { sidebarOrder.save() }
        current = kept ?? editedIndex ?? next.firstIndex(where: { $0.name == active.name }) ?? 0
        refreshList()
        nav.contentView.scroll(to: offset)
        nav.reflectScrolledClipView(nav.contentView)
        if kept == nil {
            choose(current, connect: false, saveDraft: false)
        } else if active.name != next[current].name {
            name.stringValue = next[current].name
            outputLabel.stringValue = outputLabel.stringValue.replacingOccurrences(of: active.name, with: next[current].name)
        }
        return true
    }

    private func saveProfiles(_ updated: [EnvironmentProfile], editedIndex: Int? = nil) throws {
        let directory = profileFile.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let fd = open(directory.appendingPathComponent(".profiles.lock").path, O_RDWR | O_CREAT, 0o600)
        guard fd >= 0 else { throw AppFailure(message: "无法锁定环境配置") }
        defer { close(fd) }
        guard flock(fd, LOCK_EX) == 0 else { throw AppFailure(message: "环境配置正在使用") }
        let saved = FileManager.default.fileExists(atPath: profileFile.path)
            ? try EnvironmentProfile.decode(Data(contentsOf: profileFile)) : []
        guard saved == custom else { throw AppFailure(message: "其他窗口已更新列表，自动刷新后请重试。") }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let data = try encoder.encode(updated)
        let applied = try applyProfiles(updated, editedIndex: editedIndex) {
            try data.write(to: profileFile, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: profileFile.path)
        }
        guard applied else { throw AppFailure(message: "环境正在使用，请在命令结束后再修改目标。") }
        profileBytes = data
        pendingBytes = nil
    }

    @objc private func foldGroup(_ sender: NSButton) {
        guard profiles.indices.contains(sender.tag) else { return }
        let group = groupName(sender.tag)
        if !folded.insert(group).inserted { folded.remove(group) }
        UserDefaults.standard.set(Array(folded), forKey: "foldedGroups")
        let offset = nav.contentView.bounds.origin
        refreshList()
        nav.contentView.scroll(to: offset)
        nav.reflectScrolledClipView(nav.contentView)
    }

    @objc private func openGroupMenu(_ sender: NSButton) {
        sender.menu?.popUp(positioning: nil, at: NSPoint(x: 0, y: 0), in: sender)
    }

    @objc private func renameGroup(_ item: NSMenuItem) {
        guard let old = item.representedObject as? String else { return }
        let form = alert("重命名分组", "输入「" + old + "」的新名称。")
        let field = NSTextField(string: old)
        field.frame.size = NSSize(width: 280, height: 24)
        form.accessoryView = field
        form.window.initialFirstResponder = field
        form.addButton(withTitle: "保存")
        form.addButton(withTitle: "取消")
        while form.runModal() == .alertFirstButtonReturn {
            let name = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            if name == old { return }
            guard !name.isEmpty, !profiles.indices.contains(where: { groupName($0) == name }) else {
                form.informativeText = name.isEmpty ? "请输入分组名称。" : "已有同名分组，请换一个名称。"
                continue
            }
            var updated = custom
            for index in profiles.indices where groupName(index) == old {
                updated[index].group = name
            }
            let previousOrder = sidebarOrder
            let previousFolded = folded
            sidebarOrder.renameGroup(old, to: name)
            if folded.remove(old) != nil { folded.insert(name) }
            do {
                try saveProfiles(updated)
                UserDefaults.standard.set(Array(folded), forKey: "foldedGroups")
            } catch {
                sidebarOrder = previousOrder
                folded = previousFolded
                failure(error)
            }
            return
        }
    }

    @objc private func moveGroup(_ item: NSMenuItem) {
        let i = item.tag
        guard !busy, custom.indices.contains(i) else { return }
        let form = alert("移动「" + custom[i].name + "」", "选择已有分组，或输入新分组名称。")
        let field = groupField(groupName(item.tag))
        form.accessoryView = field
        form.window.initialFirstResponder = field
        form.addButton(withTitle: "保存")
        form.addButton(withTitle: "取消")
        guard form.runModal() == .alertFirstButtonReturn else { return }
        var updated = custom
        let group = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        updated[i].group = group.isEmpty ? nil : group
        do {
            try saveProfiles(updated)
        } catch { failure(error) }
    }

    @objc private func deleteEnvironment(_ item: NSMenuItem) {
        let index = item.tag
        guard !busy, custom.indices.contains(index) else { return }
        guard !running.contains(index) else {
            alert("环境正在使用", "请在相关命令结束后删除。").runModal()
            return
        }
        let prompt = alert("删除「" + profiles[index].name + "」？", "仅移除本机环境配置。个人 SSH 配置会保留。")
        prompt.addButton(withTitle: "取消")
        prompt.addButton(withTitle: "删除")
        guard prompt.runModal() == .alertSecondButtonReturn else { return }
        var updated = custom
        updated.remove(at: index)
        do {
            try saveProfiles(updated)
        } catch { failure(error) }
    }

    @objc private func addEnvironment() {
        showEnvironmentForm()
    }


    @objc private func editEnvironment() {
        guard custom.indices.contains(current) else { return }
        showEnvironmentForm(index: current)
    }

    private func showEnvironmentForm(index: Int? = nil) {
        let old = index.map { custom[$0] } ?? .empty
        let form = alert(index == nil ? "添加环境" : "编辑环境", "用户、端口和登录方式由个人 ~/.ssh/config 决定。")
        let view = NSView(frame: rect(0, 0, 418, 222))
        func field(_ title: String, _ value: String, _ hint: String, y: CGFloat) -> NSTextField {
            let input = NSTextField(string: value)
            input.placeholderString = hint
            input.frame = rect(108,y,304,24)
            input.setAccessibilityLabel(title)
            label(NSTextField(labelWithString: title), rect(0,y+2,104,22), .systemFont(ofSize: 13), in: view)
            view.addSubview(input)
            return input
        }
        let title = field("环境名", index == nil ? "" : old.name, "dev-apps", y: 190)
        let host = field("SSH 别名", old.host, "team-dev", y: 154)
        let group = field("分组", old.group ?? "", "可选", y: 118)
        let kube = NSButton(checkboxWithTitle: "使用远程 kubectl", target: nil, action: nil)
        kube.frame = rect(108,84,280,24)
        kube.state = old.kubectl ? .on : .off
        view.addSubview(kube)
        let ns = field("命名空间", old.namespace, "可选", y: 46)
        let config = field("kubeconfig", old.kubeconfig, "远端绝对路径，可选", y: 10)
        form.accessoryView = view
        form.window.initialFirstResponder = title
        form.addButton(withTitle: "保存")
        form.addButton(withTitle: "取消")
        func value(_ input: NSTextField) -> String { input.stringValue.trimmingCharacters(in: .whitespacesAndNewlines) }
        while form.runModal() == .alertFirstButtonReturn {
            let updated = EnvironmentProfile(name: value(title), host: value(host), kubectl: kube.state == .on,
                                kubeconfig: value(config), namespace: value(ns), group: value(group).isEmpty ? nil : value(group))
            var list = custom
            if let index { list[index] = updated } else { list.append(updated) }
            do {
                try saveProfiles(list, editedIndex: index)
                search.stringValue = ""
                folded.remove(updated.group ?? "自定义环境")
                refreshList()
                choose(index ?? list.count-1, connect: false)
                return
            } catch {
                form.informativeText = error.localizedDescription
            }
        }
    }
}
