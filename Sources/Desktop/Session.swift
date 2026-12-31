import AppKit
import TianshuCore

func localProcess(_ path: String, _ args: [String], deadline: TimeInterval = 35) throws -> (status: Int32, output: String) {
    let task = Process()
    task.executableURL = URL(fileURLWithPath: path)
    task.arguments = args
    task.standardInput = FileHandle.nullDevice
    let pipe = Pipe()
    task.standardOutput = pipe
    task.standardError = pipe
    try task.run()
    let timer = DispatchWorkItem { if task.isRunning { task.terminate() } }
    DispatchQueue.global().asyncAfter(deadline: .now() + deadline, execute: timer)
    defer { timer.cancel() }
    var output = Data()
    var truncated = false
    let limit = 500_000
    repeat {
        let chunk = pipe.fileHandleForReading.readData(ofLength: 32768)
        if chunk.isEmpty { break }
        let remaining = limit - output.count
        output.append(chunk.prefix(remaining))
        if chunk.count > remaining { truncated = true }
    } while true
    task.waitUntilExit()
    let notice = truncated ? "\n… 输出超过 500 KB，后续内容已截断。" : ""
    return (task.terminationStatus, String(decoding: output, as: UTF8.self) + notice)
}

// A workbench owns a directory even when its SSH master serves several environments.
// Restore paths as quoted data. Never replay a cd expression or run in the wrong folder.
struct ShellDirectory {
    var path: String?
    var previous: String?

    func prepare(_ command: String) -> String {
        guard let path else { return command }
        let restore = "cd -- " + shellQuote(path) + " || { echo '无法进入上次的目录，命令未执行。请单独执行 cd 回到主目录。' >&2; exit 1; }\n"
        let old = previous.map { "export OLDPWD=" + shellQuote($0) } ?? "unset OLDPWD"
        return restore + old + "\n" + command
    }
}

// Only track the short-lived session process. The persistent SSH master may
// still be serving other windows, tunnels or transfers when a session ends.
final class SessionJob {
    let started = ProcessInfo.processInfo.systemUptime
    private let lock = NSLock()
    private var child: Process?
    private var stopped = false
    let trackStart: Bool
    private var receivedStart = false

    private let directory: ShellDirectory?
    let directoryTag: String?

    init(trackStart: Bool = false, directory: ShellDirectory? = nil) {
        self.trackStart = trackStart
        self.directory = directory
        self.directoryTag = directory == nil ? nil : UUID().uuidString
    }

    // Only the generated kubectl command gets a one-byte start signal.
    // It travels in the same SSH channel, without a separate round trip.
    func remoteCommand(_ command: String) -> String {
        guard let directory, let directoryTag else {
            return trackStart ? "printf '\\036'; " + command : command
        }
        // Report the shell's logical directory on exit, including after compound commands.
        // Keep metadata separate from redirections, with no extra SSH round trip.
        let report = "{ command printf '\\000\(directoryTag)\\000'; command pwd -L; command printf '\\000%s\\000' \"${OLDPWD-}\"; } >&9"
        let tracked = "exec 9>&1\ntrap " + shellQuote(report) + " EXIT\n" + command
        if ["cd", "cd ~", "cd /"].contains(command), let path = directory.path {
            // Also allow recovery if the saved directory has been removed.
            return "cd -- " + shellQuote(path) + " 2>/dev/null || :\n" + tracked
        }
        return directory.prepare(tracked)
    }

    func markStarted() {
        lock.lock()
        receivedStart = true
        lock.unlock()
    }

    var phase: String {
        guard trackStart else { return "命令执行中" }
        lock.lock()
        defer { lock.unlock() }
        return receivedStart ? "远端已响应 · 等待结果" : "等待远端响应"
    }

    func launch(_ task: Process) throws {
        lock.lock()
        defer { lock.unlock() }
        guard !stopped else { throw CancellationError() }
        try task.run()
        child = task
    }

    func cancel() {
        lock.lock()
        stopped = true
        let task = child
        lock.unlock()
        if let task, task.isRunning { task.terminate() }
    }

    var cancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return stopped
    }
}

struct OutputPosition {
    var origin: NSPoint = .zero
    var selection = NSRange(location: 0, length: 0)
}

// Inactive environments retain an anonymous file and a small prefix, not a second full transcript.
final class CommandCapture {
    private let file: FileHandle
    private let lock = NSLock()
    let status: Int32
    private static let previewBytes = 48_000
    private(set) var preview = ""
    private(set) var needsFullRead = false
    var position = OutputPosition()  // accessed only on the main thread
    var folds = Set<Int>()
    private var markerOffset: Int?
    private(set) var directory: ShellDirectory?

    // The two NUL-terminated paths are at the end even when the preview was truncated.
    // SSH can deliver some stderr after stdout. Preserve those bytes as well.
    private func extractDirectory(_ tag: String) throws {
        let end = try file.seekToEnd()
        let start = end - min(end, 32768)
        try file.seek(toOffset: start)
        guard let tail = try file.readToEnd(),
              let marker = tail.range(of: Data(("\0" + tag + "\0").utf8), options: .backwards),
              let split = tail[marker.upperBound...].firstIndex(of: 0),
              let last = tail[(split + 1)...].firstIndex(of: 0) else { return }
        let offset = start + UInt64(marker.lowerBound)
        try file.seek(toOffset: offset)
        try file.write(contentsOf: tail[(last + 1)...])
        try file.truncate(atOffset: offset + UInt64(tail.count - last - 1))
        let pwd = tail[marker.upperBound..<split]
        guard pwd.last == 10, let path = String(data: pwd.dropLast(), encoding: .utf8), path.hasPrefix("/") else { return }
        let old = String(data: tail[(split + 1)..<last], encoding: .utf8)
        directory = ShellDirectory(path: path, previous: old?.hasPrefix("/") == true ? old : nil)
    }

    private static func clean(_ bytes: Data, markerOffset: Int?) -> String {
        guard let i = markerOffset, i < bytes.count, bytes[i] == 0x1e else {
            return String(decoding: bytes, as: UTF8.self)
        }
        var copy = bytes
        copy.remove(at: i)
        return String(decoding: copy, as: UTF8.self)
    }

    // Leave an incomplete scalar for the next pread. Malformed bytes still make progress.
    private static func completePrefix(_ bytes: ArraySlice<UInt8>) -> Int {
        var end = bytes.endIndex
        while end > bytes.startIndex && bytes.endIndex - end < 4 {
            end -= 1
            let byte = bytes[end]
            if byte & 0xc0 == 0x80 { continue }
            let width = byte < 0xc2 ? 1 : byte < 0xe0 ? 2 : byte < 0xf0 ? 3 : byte < 0xf5 ? 4 : 1
            return end + width > bytes.endIndex ? end - bytes.startIndex : bytes.count
        }
        return bytes.count
    }

    init(executable: String, arguments: [String], command: String, job: SessionJob, deadline: TimeInterval, onChunk: (String) -> Void) throws {
        guard let stream = tmpfile() else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
        let fd = dup(fileno(stream))
        fclose(stream)
        guard fd >= 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
        file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        let header = Data(("$ " + command + "\n").utf8)
        try file.write(contentsOf: header)
        let task = Process()
        task.executableURL = URL(fileURLWithPath: executable)
        task.arguments = arguments
        task.standardInput = FileHandle.nullDevice
        task.standardOutput = file
        task.standardError = file
        let finished = DispatchSemaphore(value: 0)
        task.terminationHandler = { _ in finished.signal() }
        try job.launch(task)
        let timeout = DispatchWorkItem { if task.isRunning { job.cancel() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + deadline, execute: timeout)
        // Read only new bytes and leave the child's shared file position untouched.
        // The final read below includes the unstreamed tail even if the producer outruns us.
        var offset = header.count
        var buffer = [UInt8](repeating: 0, count: 256 * 1024)
        while finished.wait(timeout: .now() + .milliseconds(150)) == .timedOut {
            let count = pread(fd, &buffer, buffer.count, off_t(offset))
            guard count > 0 else { continue }
            var slice = buffer[..<count]
            if job.trackStart, offset == header.count, slice.first == 0x1e {
                slice = slice.dropFirst()
                offset += 1
                job.markStarted()
            }
            // Never stream the directory trailer, including a split tag. The final
            // read removes just that trailer and preserves any following stderr.
            let nul = job.directoryTag == nil ? nil : slice.firstIndex(of: 0)
            if let nul { slice = slice[..<nul] }
            let size = Self.completePrefix(slice)
            onChunk(String(decoding: slice.prefix(size), as: UTF8.self))
            offset += size
            if nul != nil { break }
        }
        task.waitUntilExit()
        timeout.cancel()
        status = task.terminationStatus
        if let tag = job.directoryTag { try extractDirectory(tag) }
        let size = try file.seekToEnd()
        try file.seek(toOffset: 0)
        let bytes = try file.read(upToCount: Self.previewBytes) ?? Data()
        needsFullRead = size > bytes.count
        markerOffset = job.trackStart ? header.count : nil
        preview = Self.clean(bytes, markerOffset: markerOffset)
    }

    func fullText() throws -> String {
        if !needsFullRead { return preview }
        lock.lock()
        defer { lock.unlock() }
        try file.seek(toOffset: 0)
        return Self.clean(try file.readToEnd() ?? Data(), markerOffset: markerOffset)
    }
}


extension EnvironmentProfile {
    // Used only as a view model for first launch and after removing the last entry.
    static var empty: Self { Self(name: "天枢 Team", host: "") }
    static func expanded(_ stored: [Self]) -> [Self] { stored.isEmpty ? [.empty] : stored }
    var isWorkbench: Bool { !host.isEmpty }
    var commandHost: JumpHost { JumpHost(profile: self) }
    var detail: String {
        guard isWorkbench else { return "使用个人 OpenSSH 配置" }
        if !kubectl { return "SSH" }
        let ns = namespace.isEmpty ? "默认命名空间" : namespace
        let config = kubeconfig.isEmpty ? "默认 kubeconfig" : (kubeconfig as NSString).lastPathComponent
        return ns + "  ·  " + config
    }

    // Inspect only the kubectl verb. SSH receives the original command including all quoting.
    func editorCommand(_ input: String) -> String? {
        let scanner = Scanner(string: input)
        scanner.charactersToBeSkipped = nil
        let wordPattern = #"(?:\\.|"[^"]*"|'[^']*'|[^\s"'\\|;&<>])+"#
        func nextWord() -> String? {
            _ = scanner.scanCharacters(from: .whitespaces)
            guard let token = scanner.string[scanner.currentIndex...].range(of: wordPattern, options: [.regularExpression, .anchored]) else { return nil }
            scanner.currentIndex = token.upperBound
            return String(input[token])
        }
        if !kubectl {
            guard let tool = nextWord() else { return nil }
            let executable = (tool as NSString).lastPathComponent
            if ["vi", "vim", "nvim", "nano"].contains(executable) { return executable }
            guard executable == "kubectl" else { return nil }
        }
        let valueOptions: Set<String> = ["-n", "--namespace", "--context", "--kubeconfig", "--cluster", "--user",
            "--as", "--as-group", "--as-uid", "--server", "-s", "--token", "--request-timeout", "--cache-dir",
            "--certificate-authority", "--client-certificate", "--client-key", "--tls-server-name", "-v", "--v", "--vmodule", "--profile", "--profile-output"]
        while let word = nextWord() {
            if word == "--" { return nextWord() == "edit" ? "kubectl edit" : nil }
            if !word.hasPrefix("-") { return word == "edit" ? "kubectl edit" : nil }
            if valueOptions.contains(word) && nextWord() == nil { return nil }
        }
        return nil
    }


    func sameTarget(as other: EnvironmentProfile) -> Bool {
        host == other.host && kubectl == other.kubectl && kubeconfig == other.kubeconfig && namespace == other.namespace
    }

    static func indexMap(from old: [EnvironmentProfile], to new: [EnvironmentProfile],
                         editedIndex: Int? = nil) -> [Int: Int] {
        var mapping: [Int: Int] = [:]
        var available = Set(new.indices)
        for i in old.indices {
            if let j = available.first(where: { new[$0].name == old[i].name && new[$0].sameTarget(as: old[i]) }) {
                mapping[i] = j
                available.remove(j)
            }
        }

        for i in old.indices where mapping[i] == nil && i == editedIndex {
            if available.contains(i), new[i].sameTarget(as: old[i]) {
                mapping[i] = i
                available.remove(i)
            }
        }
        let missing = old.indices.filter { mapping[$0] == nil }
        for i in missing {
            let candidates = available.filter { new[$0].sameTarget(as: old[i]) }
            if candidates.count == 1, let j = candidates.first,
               !missing.contains(where: { $0 != i && old[$0].sameTarget(as: old[i]) }) {
                mapping[i] = j
                available.remove(j)
            }
        }
        return mapping
    }
}

struct JumpHost {
    let profile: EnvironmentProfile
    var interactiveArguments: [String] { profile.sshArguments(interactive: true) }
    func execute(_ command: String) throws -> (status: Int32, output: String) {
        try localProcess("/usr/bin/ssh", profile.sshArguments(interactive: false) + [command])
    }
    func capture(_ command: String, job: SessionJob, deadline: TimeInterval = 35,
                 onChunk: (String) -> Void) throws -> CommandCapture {
        try CommandCapture(executable: "/usr/bin/ssh",
                           arguments: profile.sshArguments(interactive: false) + [job.remoteCommand(command)],
                           command: command, job: job, deadline: deadline, onChunk: onChunk)
    }
}
