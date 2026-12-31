import Foundation

public struct AppFailure: LocalizedError {
    public let message: String
    public init(message: String) { self.message = message }
    public var errorDescription: String? { message }
}

public func shellQuote(_ value: String) -> String {
    "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
}

// The only SSH destination supplied by the application is one validated Host alias.
// User, port, identity and connection sharing belong to each user's OpenSSH setup.
public struct EnvironmentProfile: Codable, Equatable {
    public var name: String
    public var host: String
    public var group: String?
    public var kubectl: Bool
    public var kubeconfig: String
    public var namespace: String

    public init(name: String, host: String, kubectl: Bool = false, kubeconfig: String = "",
                 namespace: String = "", group: String? = nil) {
        self.name = name
        self.host = host
        self.group = group
        self.kubectl = kubectl
        self.kubeconfig = kubeconfig
        self.namespace = namespace
    }

    enum CodingKeys: String, CodingKey, CaseIterable {
        case name, host, group, kubectl, kubeconfig, namespace
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(name: try c.decode(String.self, forKey: .name),
                  host: try c.decode(String.self, forKey: .host),
                  kubectl: try c.decodeIfPresent(Bool.self, forKey: .kubectl) ?? false,
                  kubeconfig: try c.decodeIfPresent(String.self, forKey: .kubeconfig) ?? "",
                  namespace: try c.decodeIfPresent(String.self, forKey: .namespace) ?? "",
                  group: try c.decodeIfPresent(String.self, forKey: .group))
    }

    public static var file: URL {
        if let file = ProcessInfo.processInfo.environment["TIANSHU_CONFIG"], !file.isEmpty {
            return URL(fileURLWithPath: file)
        }
        return FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".config/tianshu-team/environments.json")
    }

    public static func decode(_ data: Data) throws -> [Self] {
        let fields = Set(CodingKeys.allCases.map(\.rawValue))
        guard let rows = try JSONSerialization.jsonObject(with: data) as? [[String: Any]],
              rows.allSatisfy({ fields.isSuperset(of: $0.keys) }) else {
            throw AppFailure(message: "环境须为 JSON 数组，只接受 name、host、group、kubectl、namespace 和 kubeconfig。")
        }
        let result = try JSONDecoder().decode([Self].self, from: data)
        try validate(result)
        return result
    }

    public static func validate(_ rows: [Self]) throws {
        var names = Set<String>()
        for row in rows {
            let values = [row.name, row.host, row.namespace, row.kubeconfig] + [row.group].compactMap { $0 }
            guard values.allSatisfy({ $0.rangeOfCharacter(from: .controlCharacters) == nil &&
                $0 == $0.trimmingCharacters(in: .whitespacesAndNewlines) }),
                  !row.name.isEmpty, !row.name.hasPrefix("-"), names.insert(row.name).inserted,
                  row.group != "" else { throw AppFailure(message: "环境名须唯一。请检查空名称、首尾空格和控制字符。") }
            guard row.host.range(of: #"^[a-zA-Z0-9][a-zA-Z0-9._-]{0,252}$"#, options: .regularExpression) != nil else {
                throw AppFailure(message: "请填写 SSH Host 别名或主机名。端口、用户和认证在个人 SSH 配置中设置。")
            }
            guard row.kubectl || (row.namespace.isEmpty && row.kubeconfig.isEmpty),
                  row.namespace.isEmpty || row.namespace.range(of: #"^[a-z0-9](?:[-a-z0-9]{0,61}[a-z0-9])?$"#, options: .regularExpression) != nil,
                  row.kubeconfig.isEmpty || row.kubeconfig.hasPrefix("/") else {
                throw AppFailure(message: "请启用 kubectl 并核对命名空间。kubeconfig 使用远端绝对路径，留空使用默认配置。")
            }
        }
    }

    public func sshArguments(interactive: Bool) -> [String] {
        precondition(!host.isEmpty && !host.hasPrefix("-"))
        return [interactive ? "-tt" : "-T", "-o", "StrictHostKeyChecking=yes", "-o", "ConnectTimeout=10",
                "-o", "ClearAllForwardings=yes", "-o", "ForwardAgent=no", "-o", "ForwardX11=no"]
            + (interactive ? [] : ["-o", "BatchMode=yes"]) + ["--", host]
    }

    public var probe: String { kubectl ? prefix + "config current-context" : "hostname" }
    public var prefix: String { kubectl ? kubectlPrefix(completion: false) : "" }

    public func kubectlPrefix(completion: Bool) -> String {
        var line = completion ? "kubectl __completeNoDesc --request-timeout=8s" : "kubectl --request-timeout=15s"
        if !kubeconfig.isEmpty { line += " --kubeconfig=" + shellQuote(kubeconfig) }
        if !namespace.isEmpty { line += " -n " + shellQuote(namespace) }
        return line + " "
    }

    public func cliCommand(_ args: [String], kubernetes: Bool) throws -> String {
        guard let first = args.first, !first.isEmpty else { throw AppFailure(message: "缺少命令。") }
        guard !kubernetes || kubectl else { throw AppFailure(message: "当前环境未启用 kubectl。") }
        return (kubernetes ? prefix : "") + args.map(shellQuote).joined(separator: " ")
    }
}
