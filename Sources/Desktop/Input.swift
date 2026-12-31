import AppKit
import TianshuCore

struct CommandHistory {
    private(set) var entries: [String] = []
    private var position: Int?
    private var draft = ""

    mutating func stopBrowsing() {
        position = nil
        draft = ""
    }

    mutating func record(_ command: String) {
        stopBrowsing()
        guard entries.last != command else { return }
        entries.append(command)
        if entries.count > 100 { entries.removeFirst() }
    }

    mutating func recall(older: Bool, input: String) -> String? {
        if older {
            guard !entries.isEmpty else { return nil }
            if position == nil { draft = input }
            let index = max(0, (position ?? entries.count) - 1)
            position = index
            return entries[index]
        }
        guard let index = position else { return nil }
        if index + 1 < entries.count {
            position = index + 1
            return entries[index + 1]
        }
        let original = draft
        stopBrowsing()
        return original
    }
}

struct CompletionToken {
    let input: String
    let caret: NSRange
    let range: NSRange
    let prefix: String
    let preceding: [String]
    let pipeline: Bool

    init?(_ editor: NSTextView) {
        input = editor.string
        caret = editor.selectedRange()
        guard !editor.hasMarkedText(), caret.length == 0,
              let cursor = Range(caret, in: input)?.lowerBound else { return nil }
        var words: [String] = [], word = "", start = input.startIndex
        var quote: Character?, escaped = false, inWord = false, pipe = false
        for i in input[..<cursor].indices {
            let c = input[i]
            if !inWord { start = i }
            if escaped { word.append(c); escaped = false }
            else if c == "\\" && quote != "'" { escaped = true; inWord = true }
            else if let open = quote {
                if c == open { quote = nil } else { word.append(c) }
            } else if c == "'" || c == "\"" { quote = c; inWord = true }
            else if c == "|" { words.removeAll(); word = ""; pipe = true; inWord = false }
            else if c == " " || c == "\t" {
                if inWord { words.append(word); word = ""; inWord = false }
            } else if ";&`$()<>\n".contains(c) { return nil }
            else { inWord = true; word.append(c) }
        }
        if !inWord { start = cursor }
        prefix = word
        preceding = words
        pipeline = pipe
        var end = cursor
        while end < input.endIndex {
            let c = input[end]
            if escaped { escaped = false }
            else if c == "\\" && quote != "'" { escaped = true }
            else if let open = quote { if c == open { quote = nil } }
            else if c == "'" || c == "\"" { quote = c }
            else if c.isWhitespace || "|;&`$()<>".contains(c) { break }
            end = input.index(after: end)
        }
        range = NSRange(start..<end, in: input)
    }

    // Quote shell metacharacters even when candidates come from remote file listings.
    static func escaped(_ word: String) -> String {
        let literal = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_./:=@,+%"))
        return word.enumerated().map { i,c in
            if (i == 0 && c == "~" && word.hasPrefix("~/")) || c.unicodeScalars.allSatisfy(literal.contains) {
                return String(c)
            }
            return "\\" + String(c)
        }.joined()
    }
}

struct CompletionChoices {
    let words: [String]
    var noSpace = false
}

enum TerminalCompletion {
    static let verbs = ["get","describe","logs","exec","top","rollout","config","version","api-resources","apply","edit","delete","scale","port-forward"]
    static let shell = ["awk","bash","cat","cd","cp","curl","cut","df","du","echo","env","find","grep","head","hostname","jq","kubectl","less","ls","mkdir","mv","ps","pwd","rg","sed","sort","tail","tar","tee","uname","uniq","wc","which","xargs"]
    static let kinds = ["pods","ingress","services","configmaps","namespaces","deployments","daemonsets","statefulsets","events","nodes","wasmplugin","mcpbridge","envoyfilter"]

    static func kubectlArgs(_ token: CompletionToken, profile: EnvironmentProfile) -> [String]? {
        if profile.kubectl && !token.pipeline { return token.preceding }
        guard token.preceding.first == "kubectl" else { return nil }
        return Array(token.preceding.dropFirst())
    }

    static func configPath(_ prefix: String, after args: [String]) -> (option: String, value: String)? {
        let key = "--kubeconfig="
        if args.contains("--") { return nil }
        if prefix.hasPrefix(key) { return (key, String(prefix.dropFirst(key.count))) }
        if args.last == "--kubeconfig" { return ("", prefix) }
        return nil
    }

    static func offline(_ token: CompletionToken, profile: EnvironmentProfile) -> CompletionChoices {
        guard let args = kubectlArgs(token, profile: profile) else {
            return CompletionChoices(words: token.preceding.isEmpty ? shell : [])
        }
        if token.prefix.hasPrefix("--") && !args.contains("--") {
            return CompletionChoices(words: ["--kubeconfig", "--context", "--namespace", "--output", "--help"])
        }
        if args.isEmpty { return CompletionChoices(words: verbs) }
        if args.last == "-o" { return CompletionChoices(words: ["yaml","wide","json","name"]) }
        return CompletionChoices(words: args.count == 1 && ["get","describe","edit","delete"].contains(args[0]) ? kinds : [])
    }

    static func remote(_ token: CompletionToken, profile: EnvironmentProfile, directory: ShellDirectory?) throws -> CompletionChoices {
        let host = profile.commandHost
        if let args = kubectlArgs(token, profile: profile) {
            if let path = configPath(token.prefix, after: args) {
                let candidates = try paths(host, directory: directory, prefix: path.value, directories: false, extensions: [])
                return CompletionChoices(words: candidates.words.map { path.option + $0 })
            }
            let line = profile.kubectlPrefix(completion: true) + (args + [token.prefix]).map(shellQuote).joined(separator: " ")
            let result = try host.execute((directory?.prepare(line) ?? line) + " 2>/dev/null")
            var lines = result.output.split(whereSeparator: \.isNewline).map(String.init)
            guard result.status == 0, let directive = lines.popLast(), directive.first == ":",
                  let flags = Int(directive.dropFirst()), flags & 1 == 0 else {
                return offline(token, profile: profile)
            }
            if flags & 24 != 0 || (lines.isEmpty && flags & 4 == 0) {
                return try paths(host, directory: directory, prefix: token.prefix, directories: flags & 16 != 0,
                                 extensions: flags & 8 != 0 ? lines : [])
            }
            return CompletionChoices(words: lines.map { String($0.prefix(while: { $0 != "\t" })) }, noSpace: flags & 2 != 0)
        }
        if token.preceding.isEmpty && !token.prefix.contains("/") {
            if token.prefix.isEmpty { return CompletionChoices(words: shell) }
            let script = #"compgen -A command -- "$1""#
            let result = try host.execute("bash --noprofile --norc -c " + shellQuote(script) + " _ " + shellQuote(token.prefix))
            let words = result.output.split(whereSeparator: \.isNewline).map(String.init)
            return CompletionChoices(words: result.status == 0 ? words : shell)
        }
        return try paths(host, directory: directory, prefix: token.prefix, directories: token.preceding.first == "cd", extensions: [])
    }

    private static func paths(_ host: JumpHost, directory: ShellDirectory?, prefix: String, directories: Bool, extensions: [String]) throws -> CompletionChoices {
        let script = #"""
        p=$1
        base=""
        case "$p" in "~/"*) base="$HOME/"; p="$base${p:2}" ;; esac
        shopt -s nullglob
        [[ $p == .* || $p == */.* ]] && shopt -s dotglob
        for f in "$p"*; do
          [[ $f != "." && $f != ".." && $f != *$'\n'* ]] || continue
          name=$f
          if [[ -n $base ]]; then name="~/${f#"$base"}"; fi
          if [[ -d $f ]]; then printf '%s/\n' "$name"
          elif [[ $2 == files ]]; then printf '%s\n' "$name"; fi
        done
        """#
        let query = "bash --noprofile --norc -c " + shellQuote(script) + " _ " + shellQuote(prefix) + (directories ? " dirs" : " files")
        let result = try host.execute(directory?.prepare(query) ?? query)
        guard result.status == 0 else { throw AppFailure(message: "远端路径查询失败") }
        let words = result.output.split(whereSeparator: \.isNewline).map(String.init).filter { file in
            file.hasSuffix("/") || extensions.isEmpty || extensions.contains { file.hasSuffix("." + $0) }
        }
        return CompletionChoices(words: words)
    }
}

final class CommandEditor: NSTextView {
    private struct Edit {
        let text: String
        let selection: NSRange
    }
    private var undoSteps: [Edit] = []
    private var redoSteps: [Edit] = []
    private var pendingEdit: Edit?
    private var restoring = false
    private var snapshot: Edit { Edit(text: string, selection: selectedRange()) }

    override func shouldChangeText(in range: NSRange, replacementString: String?) -> Bool {
        guard super.shouldChangeText(in: range, replacementString: replacementString) else { return false }
        if !restoring && replacementString != nil { pendingEdit = snapshot }
        return true
    }

    override func didChangeText() {
        if let before = pendingEdit, before.text != string {
            undoSteps.append(before)
            if undoSteps.count > 100 { undoSteps.removeFirst() }
            redoSteps.removeAll()
        }
        pendingEdit = nil
        super.didChangeText()
    }

    private func restore(_ step: Edit) {
        restoring = true
        defer { restoring = false }
        insertText(step.text, replacementRange: NSRange(location: 0, length: (string as NSString).length))
        setSelectedRange(step.selection)
    }

    override func keyDown(with event: NSEvent) {
        if !handleEditingKey(event) { super.keyDown(with: event) }
    }

    func handleEditingKey(_ event: NSEvent) -> Bool {
        guard !hasMarkedText() else { return false }
        let flags = event.modifierFlags.intersection([.control, .command, .option, .shift])
        let key = event.charactersIgnoringModifiers?.lowercased()
        if flags == .command && key == "z" {
            undoCommandEdit(nil)
            return true
        }
        if flags == [.command, .shift] && key == "z" {
            redoCommandEdit(nil)
            return true
        }
        guard flags == .control, key == "u" || key == "k" else { return false }
        let selection = selectedRange()
        let length = (string as NSString).length
        let range: NSRange
        if selection.length > 0 {
            range = selection
        } else if key == "u" {
            range = NSRange(location: 0, length: selection.location)
        } else {
            range = NSRange(location: selection.location, length: length - selection.location)
        }
        if range.length > 0 {
            insertText("", replacementRange: range)
        }
        return true
    }

    @objc func undoCommandEdit(_ sender: Any?) {
        guard let step = undoSteps.popLast() else { return }
        redoSteps.append(snapshot)
        restore(step)
    }

    @objc func redoCommandEdit(_ sender: Any?) {
        guard let step = redoSteps.popLast() else { return }
        undoSteps.append(snapshot)
        restore(step)
    }

    override func validateUserInterfaceItem(_ item: NSValidatedUserInterfaceItem) -> Bool {
        if item.action == #selector(undoCommandEdit(_:)) || item.action == #selector(redoCommandEdit(_:)) {
            guard window?.isKeyWindow == true, window?.firstResponder === self else { return false }
        }
        switch item.action {
        case #selector(undoCommandEdit(_:)): return !undoSteps.isEmpty
        case #selector(redoCommandEdit(_:)): return !redoSteps.isEmpty
        default: return super.validateUserInterfaceItem(item)
        }
    }

    func resetEditingHistory() {
        pendingEdit = nil
        undoSteps.removeAll()
        redoSteps.removeAll()
    }
}
