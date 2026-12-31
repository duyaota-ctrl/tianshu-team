import AppKit

// Launch only the test copy passed by verify-dmg.sh, with no real environments.
let bundle = URL(fileURLWithPath: CommandLine.arguments[1]).standardizedFileURL
let executable = bundle.appendingPathComponent("Contents/MacOS/TianshuTeam")
let process = Process()
process.executableURL = executable
var env = ProcessInfo.processInfo.environment
env["TIANSHU_CONFIG"] = bundle.deletingLastPathComponent().appendingPathComponent("empty.json").path
process.environment = env
try process.run()
defer {
    if process.isRunning { process.terminate() }
    process.waitUntilExit()
}
var launched = false
let deadline = Date().addingTimeInterval(20)
while process.isRunning && Date() < deadline {
    RunLoop.current.run(until: Date().addingTimeInterval(0.1))
    if let app = NSRunningApplication(processIdentifier: process.processIdentifier),
       app.bundleIdentifier == "dev.tianshu.team", app.isFinishedLaunching {
        launched = true
        break
    }
}
if !launched {
    throw NSError(domain: "TianshuTeam.Launch", code: 1, userInfo: [
        NSLocalizedDescriptionKey: "应用未完成启动，请确认构建机已登录 macOS 图形会话。"
    ])
}
print("PASS: copied app launched with an empty environment list")
