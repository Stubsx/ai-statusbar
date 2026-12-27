import Darwin
import Foundation

typealias JSONObject = [String: Any]

/// Synchronizes values shared with Foundation callbacks that may run concurrently.
final class LockedBox<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Value

    init(_ value: Value) {
        self.value = value
    }

    func set(_ value: Value) {
        lock.lock()
        self.value = value
        lock.unlock()
    }

    func get() -> Value {
        lock.lock()
        defer { lock.unlock() }
        return value
    }
}

enum JSONValue {
    static func object(from data: Data) -> JSONObject? {
        try? JSONSerialization.jsonObject(with: data) as? JSONObject
    }

    static func object(from text: String) -> JSONObject? {
        object(from: Data(text.utf8))
    }

    static func string(_ value: Any?) -> String? {
        if let value = value as? String { return value }
        if let value = value as? NSNumber { return value.stringValue }
        return nil
    }

    static func double(_ value: Any?) -> Double? {
        if let value = value as? NSNumber { return value.doubleValue }
        if let value = value as? String { return Double(value) }
        return nil
    }

    static func int(_ value: Any?) -> Int? {
        if let value = value as? NSNumber { return value.intValue }
        if let value = value as? String { return Int(value) }
        return nil
    }

    static func bool(_ value: Any?) -> Bool? {
        if let value = value as? Bool { return value }
        if let value = value as? NSNumber { return value.boolValue }
        return nil
    }
}

enum DateSupport {
    // Log tails contain many timestamps. Recreating a formatter for every row
    // also rebuilds its ICU parser. Reuse both formats and serialize access.
    private static let timestampLock = NSLock()
    private static let fractionalTimestamp: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()
    private static let ordinaryTimestamp: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter
    }()

    static func timestamp(_ value: Any?) -> TimeInterval? {
        guard let text = JSONValue.string(value), !text.isEmpty else { return nil }
        timestampLock.lock()
        defer { timestampLock.unlock() }
        if let date = fractionalTimestamp.date(from: text) { return date.timeIntervalSince1970 }
        return ordinaryTimestamp.date(from: text)?.timeIntervalSince1970
    }

    static func localDay(_ timestamp: TimeInterval) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: Date(timeIntervalSince1970: timestamp))
    }

    /// localDay 的 yyyy-MM-dd 键按字典序即为本地日历顺序。
    static func yearToDate(_ dates: some Sequence<String>, through today: String) -> [String] {
        let start = "\(today.prefix(4))-01-01"
        return dates.filter { $0 >= start && $0 <= today }
    }

    static func displayDay(_ date: Date = Date()) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "M月d日"
        return formatter.string(from: date)
    }
}

struct FileSupport {
    let manager: FileManager

    init(manager: FileManager = .default) {
        self.manager = manager
    }

    func modificationTime(_ path: String) -> TimeInterval? {
        guard let attrs = try? manager.attributesOfItem(atPath: path),
            let date = attrs[.modificationDate] as? Date
        else { return nil }
        return date.timeIntervalSince1970
    }

    func fileSize(_ path: String) -> UInt64? {
        guard let attrs = try? manager.attributesOfItem(atPath: path),
            let size = attrs[.size] as? NSNumber
        else { return nil }
        return size.uint64Value
    }

    func latest(matchingPrefix prefix: String, suffix: String, in directory: String) -> String? {
        guard let names = try? manager.contentsOfDirectory(atPath: directory) else { return nil }
        return
            names
            .filter { $0.hasPrefix(prefix) && $0.hasSuffix(suffix) }
            .map { (directory as NSString).appendingPathComponent($0) }
            .max { modificationTime($0) ?? 0 < modificationTime($1) ?? 0 }
    }

    func files(
        under root: String,
        where predicate: (String, Bool) -> Bool
    ) -> [String] {
        guard
            let enumerator = manager.enumerator(
                at: URL(fileURLWithPath: root),
                includingPropertiesForKeys: [.isRegularFileKey, .isDirectoryKey],
                options: [.skipsHiddenFiles, .skipsPackageDescendants]
            )
        else { return [] }
        var result: [String] = []
        for case let url as URL in enumerator {
            let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isDirectoryKey])
            if predicate(url.path, values?.isDirectory == true) { result.append(url.path) }
        }
        return result
    }

    func children(of root: String) -> [String] {
        (try? manager.contentsOfDirectory(atPath: root))?.map {
            (root as NSString).appendingPathComponent($0)
        } ?? []
    }

    /// 返回 root 下恰好指定层级的普通文件，用于保持 Python glob 的路径深度语义。
    func files(atDepth depth: Int, under root: String, where predicate: (String) -> Bool)
        -> [String]
    {
        guard depth > 0 else { return [] }
        var current = [root]
        if depth > 1 {
            for _ in 1..<depth {
                current = current.flatMap(children).filter { path in
                    var isDirectory: ObjCBool = false
                    return manager.fileExists(atPath: path, isDirectory: &isDirectory)
                        && isDirectory.boolValue
                }
            }
        }
        return current.flatMap(children).filter { path in
            var isDirectory: ObjCBool = false
            return manager.fileExists(atPath: path, isDirectory: &isDirectory)
                && !isDirectory.boolValue
                && predicate(path)
        }
    }

    func read(_ path: String) -> Data? {
        manager.contents(atPath: path)
    }

    func readText(_ path: String) -> String? {
        guard let data = read(path) else { return nil }
        return String(decoding: data, as: UTF8.self)
    }

    func readTail(_ path: String, bytes: Int = 256 * 1024) -> String {
        guard let handle = FileHandle(forReadingAtPath: path) else { return "" }
        defer { try? handle.close() }
        let size = (try? handle.seekToEnd()) ?? 0
        try? handle.seek(toOffset: size > UInt64(bytes) ? size - UInt64(bytes) : 0)
        return String(decoding: (try? handle.readToEnd()) ?? Data(), as: UTF8.self)
    }

    func jsonLines(_ text: String) -> [JSONObject] {
        text.split(whereSeparator: \.isNewline).compactMap {
            JSONValue.object(from: String($0).trimmingCharacters(in: .whitespaces))
        }
    }

    func ensurePrivateDirectory(_ path: String) throws {
        try manager.createDirectory(
            atPath: path,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        try manager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: path)
    }

    func writePrivateJSON(_ value: Any, to path: String) throws {
        let directory = (path as NSString).deletingLastPathComponent
        try ensurePrivateDirectory(directory)
        let data = try JSONSerialization.data(withJSONObject: value)
        try data.write(to: URL(fileURLWithPath: path), options: .atomic)
        try manager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: path)
    }

    /// 与 writePrivateJSON 同样的私有落盘语义，用于已是编码结果的 Data
    /// （如采集器 JSON 输出），避免再过一遍 JSONSerialization。
    func writePrivateData(_ data: Data, to path: String) throws {
        let directory = (path as NSString).deletingLastPathComponent
        try ensurePrivateDirectory(directory)
        try data.write(to: URL(fileURLWithPath: path), options: .atomic)
        try manager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: path)
    }
}

/// 进程探测。`output` 泛用于任意子进程；`count`/`pids` 走按实例缓存的
/// ps 快照——一轮采集里每个收集器原先各自 spawn `/bin/ps`（合计约 10 次，
/// 占单次采集耗时的大头），现在一次采集窗口内每种快照只读取一次。
/// 实例生命周期 = 一次 `LingmouCollector.collect()`，缓存不会跨轮失效。
final class ProcessSupport {
    var outputOverride: ((String, [String], TimeInterval) -> String)?
    var identityOverride: ((Int32) -> (path: String, startedAt: TimeInterval)?)?
    private var argumentLinesCache: [String]?
    private var pidLinesCache: [(pid: Int32, args: String)]?
    private var executablePathsCache: [String]?

    init(outputOverride: ((String, [String], TimeInterval) -> String)? = nil) {
        self.outputOverride = outputOverride
    }

    func output(executable: String, arguments: [String], timeout: TimeInterval = 5) -> String {
        if let outputOverride { return outputOverride(executable, arguments, timeout) }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        let processGroup = DispatchGroup()
        processGroup.enter()
        process.terminationHandler = { _ in processGroup.leave() }
        do {
            try process.run()
        } catch {
            return ""
        }
        let dataGroup = DispatchGroup()
        let captured = LockedBox(Data())
        dataGroup.enter()
        DispatchQueue.global(qos: .utility).async {
            captured.set(pipe.fileHandleForReading.readDataToEndOfFile())
            dataGroup.leave()
        }
        if processGroup.wait(timeout: .now() + timeout) == .timedOut {
            process.terminate()
            _ = processGroup.wait(timeout: .now() + 1)
        }
        _ = dataGroup.wait(timeout: .now() + 1)
        return String(decoding: captured.get(), as: UTF8.self)
    }

    private func cachedArgumentLines() -> [String] {
        if let argumentLinesCache { return argumentLinesCache }
        let lines = output(executable: "/bin/ps", arguments: ["-eo", "args="])
            .split(whereSeparator: \.isNewline).map(String.init)
        argumentLinesCache = lines
        return lines
    }

    private func cachedPidLines() -> [(pid: Int32, args: String)] {
        if let pidLinesCache { return pidLinesCache }
        let lines = output(executable: "/bin/ps", arguments: ["-eo", "pid=,args="])
            .split(whereSeparator: \.isNewline).map(String.init)
        var parsed: [(pid: Int32, args: String)] = []
        for raw in lines {
            let line = raw.trimmingCharacters(in: .whitespaces)
            guard let space = line.firstIndex(of: " ") else { continue }
            guard let pid = Int32(line[..<space].trimmingCharacters(in: .whitespaces)),
                !line[space...].trimmingCharacters(in: .whitespaces).isEmpty
            else { continue }
            parsed.append((pid, String(line[line.index(after: space)...])))
        }
        pidLinesCache = parsed
        return parsed
    }

    /// 整行子串匹配：进程首 token 不是目标名时使用（如 node 托管的 `dsh web`）。
    func count(matching substring: String, excluding excluded: [String] = []) -> Int {
        count(matchingAny: [substring], excluding: excluded)
    }

    /// 多个候选子串命中其一即计一次（同一行不重复计数）。
    func count(matchingAny substrings: [String], excluding excluded: [String] = []) -> Int {
        cachedArgumentLines()
            .reduce(into: 0) { count, line in
                guard substrings.contains(where: line.contains),
                    !excluded.contains(where: line.contains)
                else { return }
                count += 1
            }
    }

    func count(named basename: String, excluding excluded: [String] = []) -> Int {
        cachedArgumentLines()
            .reduce(into: 0) { count, rawLine in
                if !excluded.contains(where: rawLine.contains), matchesName(rawLine, basename) {
                    count += 1
                }
            }
    }

    /// App 名称和安装目录可能含空格，不能把 args 的首个 token 当作可执行文件。
    /// comm 不含命令行参数；匹配主程序完整后缀，排除 Helper 和退出后残留的崩溃上报进程。
    func isAppRunning(executableName: String) -> Bool {
        let paths: [String]
        if let executablePathsCache {
            paths = executablePathsCache
        } else {
            paths = output(executable: "/bin/ps", arguments: ["-eo", "comm="])
                .split(whereSeparator: \.isNewline)
                .map { $0.trimmingCharacters(in: .whitespaces) }
            executablePathsCache = paths
        }
        return paths.contains { $0.hasSuffix(".app/Contents/MacOS/\(executableName)") }
    }

    func isNamed(pid: Int32, basename: String) -> Bool {
        cachedPidLines().contains { $0.pid == pid && matchesName($0.args, basename) }
    }

    private func matchesName(_ line: String, _ basename: String) -> Bool {
        var tokens = line.split(whereSeparator: \.isWhitespace).map(String.init)
        while let first = tokens.first, first.contains("=") && !first.hasPrefix("/") {
            tokens.removeFirst()
        }
        guard let first = tokens.first else { return false }
        let executable = URL(fileURLWithPath: first).lastPathComponent
        let interpreted = ["python", "python3", "python3.11", "python3.12", "python3.13", "node", "bun"]
        return executable == basename || (interpreted.contains(executable)
            && tokens.dropFirst().first.map { URL(fileURLWithPath: $0).lastPathComponent == basename } == true)
    }

    /// Read the kernel's executable and start time, unaffected by rewritten argv/process titles.
    func identity(pid: Int32) -> (path: String, startedAt: TimeInterval)? {
        if let identityOverride { return identityOverride(pid) }
        var path = [CChar](repeating: 0, count: Int(4 * MAXPATHLEN))
        guard proc_pidpath(pid, &path, UInt32(path.count)) > 0 else { return nil }
        var info = proc_bsdinfo()
        let size = MemoryLayout<proc_bsdinfo>.size
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, Int32(size)) == size else { return nil }
        return (String(cString: path), Double(info.pbi_start_tvsec)
            + Double(info.pbi_start_tvusec) / 1_000_000)
    }

    /// 命令行含子串的进程 PID 列表（与 pgrep -f 同语义，复用 ps 快照）。
    func pids(matching substring: String) -> [Int] {
        cachedPidLines()
            .filter { $0.args.contains(substring) }
            .map { Int($0.pid) }
    }
}

extension Double {
    var roundedTenth: Double { (self * 10).rounded() / 10 }
}
