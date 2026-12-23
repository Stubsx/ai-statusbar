import Foundation

struct AntigravityQuotaCollector {
    let environment: CollectorEnvironment
    let processes: ProcessSupport
    let request: (URLRequest) -> JSONObject?

    private let service = "/exa.language_server_pb.LanguageServerService/"

    func collect() -> ToolQuota? {
        guard let connection = connection() else { return nil }
        if let summary = call(
            method: "RetrieveUserQuotaSummary", scheme: connection.scheme,
            port: connection.port, token: connection.token),
           let quota = quota(fromSummary: summary), !quota.windows.isEmpty {
            return quota
        }
        guard let status = call(
            method: "GetUserStatus", scheme: connection.scheme,
            port: connection.port, token: connection.token)
        else { return nil }
        return quota(fromUserStatus: status)
    }

    private func connection() -> (scheme: String, port: Int, token: String)? {
        let candidates = processes.argumentLines().filter {
            $0.args.contains("/Antigravity.app/") && $0.args.contains("/language_server ")
                && $0.args.contains("--app_data_dir antigravity")
        }
        let verified = candidates.filter { candidate in
            guard let identity = processes.identity(pid: candidate.pid) else { return false }
            return identity.path.contains("/Antigravity.app/")
                && URL(fileURLWithPath: identity.path).lastPathComponent == "language_server"
        }
        guard verified.count == 1, let candidate = verified.first,
              let token = csrfToken(for: candidate), !token.isEmpty
        else { return nil }
        let output = processes.output(
            executable: "/usr/sbin/lsof",
            arguments: ["-nP", "-iTCP", "-sTCP:LISTEN", "-a", "-p", String(candidate.pid)])
        let expression = try? NSRegularExpression(pattern: "127\\.0\\.0\\.1:(\\d+)")
        let ports = Set((expression?.matches(
            in: output, range: NSRange(output.startIndex..., in: output)) ?? []).compactMap {
                guard let range = Range($0.range(at: 1), in: output) else { return nil }
                return Int(output[range])
            }).filter { (1...65_535).contains($0) }.sorted()
        for port in ports {
            for scheme in ["https", "http"] {
                if call(method: "GetUserStatus", scheme: scheme, port: port, token: token) != nil {
                    return (scheme, port, token)
                }
            }
        }
        return nil
    }

    private func call(
        method: String, scheme: String, port: Int, token: String
    ) -> JSONObject? {
        guard let url = URL(string: "\(scheme)://127.0.0.1:\(port)\(service)\(method)") else { return nil }
        var request = URLRequest(url: url, timeoutInterval: 3)
        request.httpMethod = "POST"
        request.httpShouldHandleCookies = false
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("1", forHTTPHeaderField: "Connect-Protocol-Version")
        request.setValue(token, forHTTPHeaderField: "x-codeium-csrf-token")
        request.httpBody = try? JSONSerialization.data(withJSONObject: [
            "metadata": [
                "ideName": "antigravity", "extensionName": "antigravity",
                "ideVersion": "unknown", "locale": "en",
            ],
        ])
        return self.request(request)
    }

    private func quota(fromSummary object: JSONObject) -> ToolQuota? {
        let response = (object["response"] as? JSONObject) ?? object
        var windows: [QuotaWindow] = []
        for group in response["groups"] as? [JSONObject] ?? [] {
            let family = JSONValue.string(group["displayName"]) ?? "模型"
            for bucket in group["buckets"] as? [JSONObject] ?? [] {
                let remaining = bucket["remaining"] as? JSONObject ?? [:]
                guard let fraction = JSONValue.double(bucket["remainingFraction"])
                        ?? JSONValue.double(remaining["remainingFraction"]),
                      (0...1).contains(fraction)
                else { continue }
                let cadence = JSONValue.string(bucket["window"]) ?? ""
                let minutes = cadence == "weekly" ? 10_080 : (cadence == "5h" ? 300 : 0)
                guard minutes > 0 else { continue }
                let label = minutes == 300 ? "5小时" : "本周"
                let usedPercent = ((1 - fraction) * 100).roundedTenth
                var reset = timestamp(bucket["resetTime"] ?? remaining["resetTime"])
                // 额度已完全回满（0%）但服务端仍保留上一轮已过去的 resetTime 时，
                // 归零为“重置时间未知”，避免展示层把当前可用窗口当成过期快照过滤掉。
                if usedPercent == 0, reset > 0, reset <= environment.now {
                    reset = 0
                }
                windows.append(QuotaWindow(
                    kind: minutes == 300 ? "5h" : "week",
                    label: "\(family) · \(label)",
                    usedPercent: usedPercent,
                    resetsAt: Int(reset), windowMinutes: minutes))
            }
        }
        guard !windows.isEmpty else { return nil }
        return ToolQuota(plan: nil, windows: windows, updatedAt: Int(environment.now))
    }

    private func quota(fromUserStatus object: JSONObject) -> ToolQuota? {
        guard let status = object["userStatus"] as? JSONObject else { return nil }
        let configs = (status["cascadeModelConfigData"] as? JSONObject)?["clientModelConfigs"]
            as? [JSONObject] ?? []
        struct Candidate {
            var used: Double
            var reset: TimeInterval
        }
        var pools: [String: Candidate] = [:]
        for config in configs {
            guard let quota = config["quotaInfo"] as? JSONObject,
                  let remaining = JSONValue.double(quota["remainingFraction"]),
                  (0...1).contains(remaining)
            else { continue }
            let name = JSONValue.string(config["label"]) ?? "模型"
            let family = family(for: name)
            let candidate = Candidate(
                used: (1 - remaining) * 100, reset: timestamp(quota["resetTime"]))
            if let existing = pools[family] {
                if candidate.used > existing.used {
                    pools[family] = candidate
                } else if candidate.used == existing.used, candidate.reset > existing.reset {
                    pools[family] = candidate
                }
            } else {
                pools[family] = candidate
            }
        }
        let order = ["Gemini", "Claude + GPT"]
        let windows = pools.map { family, candidate in
            QuotaWindow(
                kind: "5h", label: "\(family) · 5小时",
                usedPercent: candidate.used.roundedTenth, resetsAt: Int(candidate.reset),
                windowMinutes: 300)
        }.sorted {
            let lhs = order.firstIndex(of: family(for: $0.label)) ?? order.count
            let rhs = order.firstIndex(of: family(for: $1.label)) ?? order.count
            return lhs == rhs ? $0.label < $1.label : lhs < rhs
        }
        guard !windows.isEmpty else { return nil }
        let plan = JSONValue.string(status["planName"])
            ?? JSONValue.string(status["plan"])
            ?? JSONValue.string((status["subscription"] as? JSONObject)?["plan"])
        return ToolQuota(plan: plan, windows: windows, updatedAt: Int(environment.now))
    }

    private func family(for model: String) -> String {
        let value = model.lowercased()
        if value.contains("claude") || value.contains("gpt") { return "Claude + GPT" }
        if value.contains("gemini") || value.contains("orchestrator") { return "Gemini" }
        return model
    }

    private func timestamp(_ value: Any?) -> TimeInterval {
        DateSupport.timestamp(value) ?? JSONValue.double(value) ?? 0
    }

    private func csrfToken(for candidate: (pid: Int32, args: String)) -> String? {
        if let token = option("csrf_token", in: candidate.args), !token.isEmpty {
            return token
        }
        let output = processes.output(
            executable: "/bin/ps",
            arguments: ["eww", "-p", String(candidate.pid), "-o", "command="])
        let pattern = "(?:^|\\s)ANTIGRAVITY_SERVER_CSRF_TOKEN=([^\\s]+)"
        guard let expression = try? NSRegularExpression(pattern: pattern),
              let match = expression.firstMatch(
                in: output, range: NSRange(output.startIndex..., in: output)),
              let range = Range(match.range(at: 1), in: output)
        else { return nil }
        return String(output[range])
    }

    private func option(_ name: String, in arguments: String) -> String? {
        let pattern = "--\(NSRegularExpression.escapedPattern(for: name))(?:=|\\s+)([^\\s]+)"
        guard let expression = try? NSRegularExpression(pattern: pattern),
              let match = expression.firstMatch(
                in: arguments, range: NSRange(arguments.startIndex..., in: arguments)),
              let range = Range(match.range(at: 1), in: arguments)
        else { return nil }
        return String(arguments[range])
    }
}

private extension ProcessSupport {
    func argumentLines() -> [(pid: Int32, args: String)] {
        output(executable: "/bin/ps", arguments: ["-eo", "pid=,args="])
            .split(whereSeparator: \.isNewline).compactMap { raw in
                let line = raw.trimmingCharacters(in: .whitespaces)
                guard let space = line.firstIndex(of: " "),
                      let pid = Int32(line[..<space].trimmingCharacters(in: .whitespaces))
                else { return nil }
                let arguments = line[line.index(after: space)...]
                    .trimmingCharacters(in: .whitespaces)
                return (pid, arguments)
            }
    }
}
