extension SessionTerminal {
    func pressTab(_ text: String) {
        precondition(executable == "/bin/bash" && window == nil)
        terminal.send(source: terminal, data: Array(text.utf8)[...])
        terminal.doCommand(by: #selector(NSResponder.insertTab(_:)))
    }
    func typeLocal(_ command: String) {
        precondition(executable == "/bin/bash" && window == nil)
        terminal.send(source: terminal, data: Array((command+"\r").utf8)[...])
    }
    var screen: String { String(decoding: terminal.getTerminal().getBufferAsData(), as: UTF8.self) }
}
extension CommandOutputView {
    func paintStrip() {
        guard let rep = strip.bitmapImageRepForCachingDisplay(in: strip.bounds) else { fatalError("no strip") }
        strip.cacheDisplay(in: strip.bounds, to: rep)
    }
}
extension Dashboard {
    func checkOutput() throws {
        buildWindow()
        folded = []
        refreshList()
        choose(0, connect:false)
        func rest(_ seconds: Double = 0.06) {
            RunLoop.main.run(until: Date().addingTimeInterval(seconds))
            window.contentView!.layoutSubtreeIfNeeded()
            output.displayIfNeeded()
        }
        precondition(navButtons.isEmpty && connectButton.isHidden && !addTabButton.isEnabled && addButton.isEnabled)
        precondition(!startPanel.isHidden && !addTabButton.title.isEmpty && !profiles[0].isWorkbench)
        let sample = [
            EnvironmentProfile(name: "dev-apps", host: "team-dev", kubectl: true, namespace: "apps", group: "开发"),
            EnvironmentProfile(name: "dev-shell", host: "team-dev", group: "开发"),
        ]
        try saveProfiles(sample)
        precondition(navButtons.count == 2 && !connectButton.isHidden)
        let data = try Data(contentsOf: profileFile)
        let decoded = try EnvironmentProfile.decode(data)
        precondition(sample == decoded)
        try saveProfiles([])
        precondition(navButtons.isEmpty && connectButton.isHidden && !startPanel.isHidden)
        try saveProfiles(sample)
        precondition(navButtons.count == 2)
        try Data("[".utf8).write(to: profileFile)
        pollProfiles()
        pollProfiles()
        precondition(custom == sample)
        try data.write(to: profileFile)
        pollProfiles()
        pollProfiles()
        resetCompletion()
        print("PASS: empty welcome, add, remove last, reload and partial write")

        let yaml = """
        $ kubectl --request-timeout=15s -n 'apps' get deploy api-demo -o yaml
        apiVersion: apps/v1
        kind: Deployment
        metadata:
          name: "api-demo"
          namespace: 'apps' # 示例
          labels:
            app: api-demo
            version: v2
        spec:
          replicas: 3
          selector:
            matchLabels:
              app: api-demo
          template:
            spec:
              containers:
              - name: proxy
                image: registry.example.org/gateway:1.0
                ports:
                - containerPort: 8080
              - name: metrics
                enabled: true
        status:
          replicas: 3
          readyReplicas: 3
        """
        command.stringValue = "get deploy api-demo -o yaml"
        verified = true
        status.stringValue = "SSH 已连接"
        status.textColor = rgb(0x60DAB5)
        outputLabel.stringValue = "输出 · dev-apps · 执行完成 · 0.17 s"
        setBusy(false)
        let blank = YAMLIndex.build("key: test\n\n# Heading\nkey2: test\n", cancelled: { false })!
        precondition(blank.roots().isEmpty)
        output.show(yaml, streaming: true)
        output.appendOutput("late: 1\n")
        precondition(!output.isYAML && output.unabridgedText.contains("late: 1"))
        displayOutput(yaml)
        wait { self.output.yaml != nil }
        rest()
        guard let index = output.yaml else { fatalError("no YAML") }
        func check(_ ok: Bool,_ what: String) {
            if !ok { print("FAIL: "+what); exit(1) }
        }
        func wait(_ ready: ()->Bool) {
            let until = Date().addingTimeInterval(4)
            while !ready() && Date() < until { rest(0.04) }
        }
        check(index.roots() == [3,9,23] && index.rows[16].end == 23 && index.rows[17].end == 21,"mapping, flush lists")
        check(YAMLIndex.matches("$ kubectl get pods -oyaml\nkind: List") && YAMLIndex.matches("$ k get --output=yaml\nx: 1"),"detection")
        check(!YAMLIndex.matches("$ echo hello\nhello"),"plain text")
        output.paintStrip()
        guard let arrow = output.gutter.first(where: { $0.1 == 3 })?.0 else { fatalError("no gutter") }
        output.foldAt(NSPoint(x:arrow.midX, y:arrow.midY))
        check(!output.string.contains("namespace:") && output.string.contains("⋯  5 行"), "fold hit target")
        output.toggleFold(17)
        output.toggleFold(16)
        output.toggleFold(16)
        check(!output.string.contains("image:") && output.string.contains("metrics"),"nested fold retained")
        output.setFolds([])
        check(output.string == yaml, "lossless unfold")
        let raw = "$ kubectl get cm -oyaml\r\n说明: 云🪐\r\ndata:\r\n  file: |-\r\n    a: 2\r\n    b: 3\r\nnext: true\r\n"
        let model = YAMLIndex.build(raw, cancelled: { false })!
        let projected = model.project(raw,folding: [2])
        let offset = (projected.text as NSString).range(of:"next:").location
        check(model.rows[4].literal && model.rows[5].literal && !model.rows[6].literal && model.line(at:projected.sourceOffset(offset)) == 6,"CRLF + CJK + literal")
        detail.stringValue = "apps  ·  默认 kubeconfig  ·  team-dev"
        let original = command.stringValue
        let local = ["--noprofile","--norc","-i"]
        launchTab(profiles[0], arguments: local)
        let first = slots[0].session
        defer { first.stopEmbedded() }
        rest()
        first.typeLocal("export ONLY_FIRST=alpha")
        first.typeLocal("printf 'one-%s\\n' \"$ONLY_FIRST\"")
        wait { first.screen.contains("one-alpha") }
        launchTab(profiles[1], arguments: local)
        let second = slots[1].session
        defer { second.stopEmbedded() }
        rest()
        second.typeLocal("printf 'two-%s\\n' \"$ONLY_FIRST\"")
        second.typeLocal("printf 'two-%s\\n' bravo")
        wait { second.screen.contains("two-bravo") }
        check(first.active && second.active && first.screen.contains("one-alpha") && !second.screen.contains("two-alpha") && second.screen.contains("two-bravo"), "isolated shells")
        check(selectedSlot == 2 && !terminalPane.isHidden && workbench.isHidden, "selected tab")
        selectSlot(0)
        rest()
        check(output.string == yaml && command.stringValue == original && first.active && second.active, "return to workbench")
        if let path = ProcessInfo.processInfo.environment["PREVIEW_DESTINATION"] {
            let view = window.contentView!
            let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(view.bounds.width),
                pixelsHigh: Int(view.bounds.height), bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
            view.cacheDisplay(in: view.bounds, to: bitmap)
            try bitmap.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: path))
        }
        window.setContentSize(window.contentMinSize)
        rest()
        check(output.visibleRect.width > 450 && tabsScroll.frame.size.width > 400,"compact layout")
        selectSlot(1)
        first.typeLocal("exit")
        wait { self.slots[0].ended }
        check(slots[0].ended && !first.active, "exited tab")
        closeSlot(1)
        check(slots.count == 1 && second.active && frontTab?.session === second,"close only this tab")
        second.typeLocal("exit")
        wait { self.slots[0].ended }
        check(slots[0].ended && !second.active, "last exited")
        closeSlot(1)
        check(selectedSlot == 0 && slots.isEmpty && !workbench.isHidden, "return")
        // Use a self-contained kubectl fixture. The only input sent is text + Tab, never a command to a server.
        let temp = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent("tab-test")
        try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: false)
        let fixture = """
        #!/bin/sh
        case "$*" in
            'completion bash') echo "complete -o default -W '--kubeconfig get' kubectl" ;;
            'completion zsh') echo '_test_kube() { if compset -P "--kubeconfig="; then _files; else compadd -- --kubeconfig; fi }; compdef _test_kube kubectl' ;;
            *) exit 64 ;;
        esac
        """
        let tool = temp.appendingPathComponent("kubectl")
        try fixture.write(to: tool, atomically: false, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: tool.path)
        try "".write(to: temp.appendingPathComponent("demo-config"), atomically: false, encoding: .utf8)
        for shell in ["bash","zsh"] {
            let rc = """
            cd "$HOME"
            export PATH="$HOME:/usr/bin:/bin"
            PS1='fixture> '
            _init_completion() { :; }
            """
            try rc.write(to: temp.appendingPathComponent(shell == "bash" ? ".bash_profile" : ".zshrc"), atomically: false, encoding: .utf8)
            let home = shellQuote(temp.path)
            let command = "export HOME=\(home) ZDOTDIR=\(home) SHELL=/bin/\(shell); " + InteractiveCompletion.command
            launchTab(profiles[0], arguments: ["--noprofile","--norc","-c",command])
            let tab = slots[0].session
            wait { tab.screen.contains("fixture>") }
            check(tab.screen.contains("fixture>"), shell + " startup")
            tab.pressTab("kubectl --kubec")
            wait { tab.screen.contains("--kubeconfig") }
            check(tab.screen.contains("--kubeconfig"), shell + " option completion")
            tab.pressTab("\u{15}kubectl --kubeconfig=dem")
            wait { tab.screen.contains("=demo-config") }
            check(tab.screen.contains("=demo-config"), shell + " path completion")
            tab.typeLocal("\u{15}exit")
            wait { self.slots[0].ended }
            check(slots[0].ended, shell + " closed")
            closeSlot(1)
        }
        let arg = TerminalCompletion.configPath("--kubeconfig=dir/file name", after: [])
        check(arg?.value == "dir/file name" && arg?.option == "--kubeconfig=", "option path")
        check(TerminalCompletion.configPath("file", after: ["--kubeconfig"])?.value == "file", "separate path")
        check(TerminalCompletion.configPath("--kubeconfig=x", after: ["exec","pod","--"]) == nil, "end of arguments")
        check(CompletionToken.escaped("--kubeconfig=dir/file name") == "--kubeconfig=dir/file\\ name", "escaped path")
        print("PASS: Tab in Bash and Zsh, workbench flag, path and escaping")
        print("PASS: YAML recognition, hit targets, nested folding, Unicode, two independent local SwiftTerm sessions and close isolation")
    }
}

let app = NSApplication.shared
app.setActivationPolicy(.prohibited)
let dev = EnvironmentProfile(name: "dev", host: "team-dev", kubectl: true, kubeconfig: "/etc/kube/demo config", namespace: "apps")
let quoted = try dev.cliCommand(["get", "pods", "a b", "c'd"], kubernetes: true)
precondition(quoted == "kubectl --request-timeout=15s --kubeconfig='/etc/kube/demo config' -n 'apps' 'get' 'pods' 'a b' 'c'\\''d'")
let ssh = dev.sshArguments(interactive: false)
precondition(ssh.suffix(2) == ["--", "team-dev"] && ssh.contains("BatchMode=yes") && ssh.contains("StrictHostKeyChecking=yes"))
precondition(dev.sshArguments(interactive: true).contains("-tt"))
for invalid in [
    #"[{"name":"dev","host":"team-dev","unknown":1}]"#,
    #"[{"name":"dev","host":"-invalid"}]"#,
    #"[{"name":"dev","host":"team-dev","namespace":"apps"}]"#,
    #"[{"name":"dev","host":"a"},{"name":"dev","host":"b"}]"#,
    #"[{"name":"dev","host":"a\nb"}]"#,
    #"[{"name":"dev","host":"a","kubectl":true,"kubeconfig":"../invalid"}]"#
] {
    precondition((try? EnvironmentProfile.decode(Data(invalid.utf8))) == nil)
}
print("PASS: shared schema, argument quoting and OpenSSH options")
try Dashboard().checkOutput()
