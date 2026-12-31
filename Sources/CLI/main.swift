import Foundation
import TianshuCore

let usage = """
tianshu list [--json]                   列出本机配置的环境
tianshu validate                        离线校验配置
tianshu check <环境名>                   检查 SSH 或 Kubernetes 上下文
tianshu exec <环境名> -- <命令> [参数…]   在指定主机执行
tianshu kube <环境名> -- <参数…>          使用配置的 kubectl 上下文
所有远程调用均不弹出登录提示，不自动重试。参数逐个传递。
"""
func fail(_ message: String, _ code: Int32) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(code)
}
let args = Array(CommandLine.arguments.dropFirst())
if args == ["--help"] || args == ["-h"] { print(usage); exit(0) }
let list = args == ["list"] || args == ["list", "--json"]
let check = args.count == 2 && args[0] == "check"
let run = args.count >= 4 && ["exec", "kube"].contains(args[0]) && args[2] == "--"
guard list || check || run || args == ["validate"] else { fail(usage, 64) }

do {
    let file = EnvironmentProfile.file
    let profiles = try EnvironmentProfile.decode(Data(contentsOf: file))
    if args == ["validate"] { print("配置有效，共 \(profiles.count) 个环境。"); exit(0) }
    if list {
        if args.last == "--json" {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
            print(String(decoding: try encoder.encode(profiles), as: UTF8.self))
        } else {
            for p in profiles { print([p.name, p.group ?? "", p.host, p.kubectl ? "kubectl" : "SSH"].joined(separator: "\t")) }
        }
        exit(0)
    }
    guard let profile = profiles.first(where: { $0.name == args[1] }) else { fail("找不到指定环境。请先运行 tianshu list。", 66) }
    let command = try check ? profile.probe : profile.cliCommand(Array(args.dropFirst(3)), kubernetes: args[0] == "kube")
    let child = Process()
    child.executableURL = URL(fileURLWithPath: "/usr/bin/ssh")
    child.arguments = profile.sshArguments(interactive: false) + [command]
    try child.run()
    child.waitUntilExit()
    exit(child.terminationReason == .exit ? child.terminationStatus : 128 + child.terminationStatus)
} catch {
    fail("无法使用环境配置或启动 SSH。\(error.localizedDescription)", 78)
}
