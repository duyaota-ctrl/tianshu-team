import AppKit
import TianshuCore

import SwiftTerm

// Apply only to new interactive tabs. Never type commands into a live PTY:
// the foreground program might be an editor, a password prompt or a gateway.
enum InteractiveCompletion {
    // Run after login profiles, once. Prefer any existing programmable completion.
    private static let bash = #"""
    if [[ -z ${__tianshu_prompt_done-} ]]; then
        __tianshu_prompt_done=1
        if [[ ${PROMPT_COMMAND-} == "$__tianshu_once" ]]; then
            unset PROMPT_COMMAND __tianshu_prompt_done
        fi
        unset __tianshu_once
        if ! complete -p kubectl >/dev/null 2>&1 && [[ $(type -P kubectl) == /* ]]; then
            if ! declare -F _init_completion >/dev/null; then
                for __ts_lib in /usr/share/bash-completion/bash_completion /etc/bash_completion /opt/homebrew/etc/profile.d/bash_completion.sh /usr/local/etc/profile.d/bash_completion.sh; do
                    if [[ -r $__ts_lib ]]; then
                        source "$__ts_lib" >/dev/null 2>&1 || :
                        break
                    fi
                done
                unset __ts_lib
            fi
            if ! complete -p kubectl >/dev/null 2>&1; then
                if declare -F _init_completion >/dev/null || declare -F _get_comp_words_by_ref >/dev/null; then
                    source <(command kubectl completion bash 2>/dev/null) >/dev/null 2>&1 || :
                fi
                # Older shells may accept process substitution without registering a rule.
                if ! complete -p kubectl >/dev/null 2>&1; then
                    complete -o default -W '--kubeconfig --namespace --context get describe logs exec apply config version' kubectl || :
                fi
            fi
        fi
    fi
    """#

    // Restore the original ZDOTDIR before loading the user's own startup files.
    // The temporary file removes itself before reading the user's .zshenv.
    private static let zsh = #"""
    if [[ -n ${TIANSHU_ZDOT_SET-} ]]; then
        export ZDOTDIR=$TIANSHU_ZDOT
    else
        unset ZDOTDIR
    fi
    unset TIANSHU_ZDOT_SET TIANSHU_ZDOT
    if [[ -r ${ZDOTDIR-$HOME}/.zshenv ]]; then
        source "${ZDOTDIR-$HOME}/.zshenv"
    fi
    __tianshu_complete_once() {
        precmd_functions=(${precmd_functions:#__tianshu_complete_once})
        unfunction __tianshu_complete_once
        [[ ${commands[kubectl]-} == /* ]] || return 0
        if (( ! $+functions[compdef] )); then
            autoload -Uz compinit
            compinit -i -D || return 0
        fi
        if [[ -z ${_comps[kubectl]-} ]]; then
            source <(command kubectl completion zsh 2>/dev/null) >/dev/null 2>&1 || :
        fi
    }
    precmd_functions+=(__tianshu_complete_once)
    """#

    private static let login = #"""
    case "${SHELL##*/}" in
        bash)
            if [ -z "${PROMPT_COMMAND-}" ]; then
                export PROMPT_COMMAND="$1" __tianshu_once="$1"
            fi
            exec "$SHELL" -il ;;
        zsh)
            if d=$(mktemp -d /tmp/tianshu-zsh.XXXXXXXX 2>/dev/null); then
                if { printf 'command unlink %s/.zshenv; command rmdir %s\n' "$d" "$d"
                     printf '%s\n' "$2"; } > "$d/.zshenv"; then
                    export TIANSHU_ZDOT_SET=${ZDOTDIR+x} TIANSHU_ZDOT=${ZDOTDIR-}
                    export ZDOTDIR=$d
                    exec "$SHELL" -il
                fi
                rmdir "$d" 2>/dev/null || :
            fi ;;
    esac
    exec "${SHELL:-/bin/sh}" -l
    """#

    static let command = "exec /bin/sh -c " + shellQuote(login) + " tianshu " + shellQuote(bash) + " " + shellQuote(zsh)
}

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
