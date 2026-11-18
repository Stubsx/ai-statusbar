import Cocoa
import Darwin

struct ToolDestination {
    let toolKey: String
    var sessionId: String? = nil
}

/// Conversation-aware routes share the same entry point as task rows and notifications.
enum NotificationRouter {
    private static let hostedCodexMarks = ["ChatGPT.app/", "Codex.app/", "app-server", "mcp-server"]
    private static var resolvingKimi = false
    /// 由 AppDelegate 注入：跳转 Kimi 网页时是否优先复用已打开的同源标签页。
    static var prefersBrowserTabReuse: () -> Bool = { false }
    static var prefersKimiDesktopSessionNavigation: () -> Bool = { false }
    private static let kimiCodeBundleID = "com.kimi.code.desktop"
    /// Kimi Code 1.0.1 only accepts auth callbacks, not conversation deep links.
    /// Resolve by bundle ID so Kimi Work and similarly named apps cannot win.
    static var kimiCodeApplicationURL: () -> URL? = {
        let running = NSRunningApplication.runningApplications(withBundleIdentifier: kimiCodeBundleID)
            .first(where: { !$0.isTerminated })?.bundleURL
        let candidates = [running, URL(fileURLWithPath: "/Applications/Kimi Code.app"),
                          FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications/Kimi Code.app"),
                          NSWorkspace.shared.urlForApplication(withBundleIdentifier: kimiCodeBundleID)]
        return candidates.compactMap { $0 }.first {
            Bundle(url: $0)?.bundleIdentifier == kimiCodeBundleID
        }
    }
    private static let dshBundleID = "com.deepseek.dsh"
    /// DeepSeek Harness 0.2.1-rc.2 only exposes application-level dsh://open links.
    static var dshApplicationURL: () -> URL? = {
        let running = NSRunningApplication.runningApplications(withBundleIdentifier: dshBundleID)
            .first(where: { !$0.isTerminated })?.bundleURL
        let candidates = [running, URL(fileURLWithPath: "/Applications/DeepSeek Harness.app"),
                          FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications/DeepSeek Harness.app"),
                          NSWorkspace.shared.urlForApplication(withBundleIdentifier: dshBundleID)]
        return candidates.compactMap { $0 }.first {
            Bundle(url: $0)?.bundleIdentifier == dshBundleID
        }
    }

    /// Rendering must never probe local servers or infer a session route from an app route.
    static func supportsSessionNavigation(forToolKey key: String, sessionId: String?,
                                          kimiWebAvailable: Bool = false) -> Bool {
        if conversationURL(forToolKey: key, sessionId: sessionId) != nil { return true }
        guard key == "kimi", sessionId.map(KimiWebInstance.validID) == true else { return false }
        if let applicationURL = kimiCodeApplicationURL() {
            return prefersKimiDesktopSessionNavigation()
                || kimiCodeSupportsWorkspaceDeepLink(applicationURL)
        }
        return kimiWebAvailable
    }

    static func supportsApplicationNavigation(forToolKey key: String) -> Bool {
        ["codex-ide", "codex-cli", "kimi", "kimi-work", "claude", "claude-desktop", "hermes", "zcode", "dsh", "antigravity"].contains(key)
    }

    static func destinationLabel(forToolKey key: String, sessionId: String? = nil) -> String {
        if conversationURL(forToolKey: key, sessionId: sessionId) != nil { return "打开这条 Codex 对话" }
        switch key {
        case "codex-ide": return "打开 Codex 应用"
        case "kimi-work": return "打开 Kimi 应用"
        case "zcode": return "打开 ZCode 应用或宿主"
        case "hermes": return "打开 Hermes 应用或宿主"
        case "kimi":
            if let applicationURL = kimiCodeApplicationURL() {
                if prefersKimiDesktopSessionNavigation(), sessionId.map(KimiWebInstance.validID) == true {
                    return "在 Kimi Code 中打开这条会话，失败时提供恢复选项"
                }
                if sessionId != nil, kimiCodeSupportsWorkspaceDeepLink(applicationURL) {
                    return "在 Kimi Code 中打开该会话所在的工作区（新对话）"
                }
                return "打开 Kimi Code 应用（会话需在应用内选择）"
            }
            return sessionId == nil ? "打开 Kimi 网页或宿主" : "打开对应 Kimi 会话或宿主"
        case "codex-cli", "claude": return "打开宿主终端或编辑器"
        case "claude-desktop": return "打开 Claude 应用"
        case "antigravity": return "打开 Antigravity 应用（会话需在应用内选择）"
        case "dsh":
            return dshApplicationURL() == nil ? "打开 DSH 页面" : "打开 DSH 应用（会话需在应用内选择）"
        default: return "暂不支持自动打开"
        }
    }

    static func openDestination(_ destination: ToolDestination) {
        openDestination(forToolKey: destination.toolKey, sessionId: destination.sessionId)
    }

    static func conversationURL(forToolKey key: String, sessionId: String?) -> URL? {
        guard key == "codex-ide", let sessionId, UUID(uuidString: sessionId) != nil else { return nil }
        return URL(string: "codex://threads/\(sessionId.lowercased())")
    }

    static func openDestination(forToolKey key: String, sessionId: String? = nil) {
        DispatchQueue.main.async {
            if let url = conversationURL(forToolKey: key, sessionId: sessionId) {
                openCodexConversation(url)
                return
            }
            switch key {
            case "codex-ide":
                if activateRunningApp(bundleID: "com.openai.codex", named: ["Codex"]) { return }
                openApplication(bundleID: "com.openai.codex", path: "/Applications/Codex.app")
            case "kimi-work":
                if activateRunningApp(bundleID: "com.moonshot.kimichat", named: ["Kimi"]) { return }
                openApplication(bundleID: "com.moonshot.kimichat", path: "/Applications/Kimi.app")
            case "zcode":
                if activateRunningApp(bundleID: "dev.zcode.app", named: ["ZCode"]) { return }
                if openHost(of: "zcode-cli", reportMissing: false) { return }
                openApplication(bundleID: "dev.zcode.app", path: "/Applications/ZCode.app")
            case "codex-cli": _ = openHost(of: "codex", excluding: hostedCodexMarks)
            case "kimi": openKimi(sessionId: sessionId)
            case "claude": _ = openHost(of: "claude", excluding: ["Claude.app/", "/claude-code/"])
            case "claude-desktop":
                if activateRunningApp(bundleID: "com.anthropic.claudefordesktop", named: ["Claude"]) { return }
                openApplication(bundleID: "com.anthropic.claudefordesktop", path: "/Applications/Claude.app")
            case "hermes":
                // named 兜底必须留空：/Applications/Hermes.app 是同名安装器，不是桌面端。
                if activateRunningApp(bundleID: "com.nousresearch.hermes", named: []) { return }
                if openHost(of: "hermes", reportMissing: false) { return }
                openApplication(bundleID: "com.nousresearch.hermes", path: hermesDesktopAppPath())
            case "dsh": openDSH()
            case "antigravity":
                if activateRunningApp(bundleID: "com.google.antigravity", named: ["Antigravity"]) { return }
                openApplication(bundleID: "com.google.antigravity", path: "/Applications/Antigravity.app")
            default:
                explain("这个工具暂不支持自动打开", detail: "请回到原工具查看对应任务。")
            }
        }
    }

    private static func openDSH() {
        guard let applicationURL = dshApplicationURL() else {
            openDSHWeb()
            return
        }
        let app = NSRunningApplication.runningApplications(withBundleIdentifier: dshBundleID)
            .first(where: { !$0.isTerminated })
        app?.unhide()
        if #available(macOS 14, *) {
            NSApp.yieldActivation(toApplicationWithBundleIdentifier: dshBundleID)
        }
        openApplication(at: applicationURL, fallback: app, onFailure: openDSHWeb)
    }

    private static func openDSHWeb() {
        if !NSWorkspace.shared.open(URL(string: "http://127.0.0.1:3080/")!) {
            explain("无法打开 DSH 页面", detail: "请确认本机 DSH Web 服务和默认浏览器可用。")
        }
    }

    private static func openKimi(sessionId: String?) {
        guard !resolvingKimi else { return }
        resolvingKimi = true
        guard let applicationURL = kimiCodeApplicationURL() else {
            openKimiWebOrHost(sessionId: sessionId)
            return
        }
        // Official workspace deep link (Kimi Code 1.1.0+): a session row lands in
        // its project (new chat). The opt-in debug bridge still wins — it resumes
        // the actual session instead of opening the workspace.
        if let sessionId, !prefersKimiDesktopSessionNavigation(),
            let url = kimiWorkspaceURL(sessionId: sessionId, applicationURL: applicationURL)
        {
            openKimiWorkspace(url, applicationURL: applicationURL) {
                openKimiApplication(applicationURL, sessionId: sessionId)
            }
            return
        }
        openKimiApplication(applicationURL, sessionId: sessionId)
    }

    private static func openKimiWorkspace(_ url: URL, applicationURL: URL,
                                          onFailure: @escaping () -> Void) {
        let app = NSRunningApplication.runningApplications(withBundleIdentifier: kimiCodeBundleID)
            .first(where: { !$0.isTerminated })
        app?.unhide()
        if #available(macOS 14, *) {
            NSApp.yieldActivation(toApplicationWithBundleIdentifier: kimiCodeBundleID)
        }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        configuration.createsNewApplicationInstance = false
        configuration.allowsRunningApplicationSubstitution = false
        NSWorkspace.shared.open([url], withApplicationAt: applicationURL,
                                configuration: configuration)
        { _, error in
            DispatchQueue.main.async {
                if error == nil { resolvingKimi = false } else { onFailure() }
            }
        }
    }

    private static func openKimiApplication(_ applicationURL: URL, sessionId: String?) {
        let app = NSRunningApplication.runningApplications(withBundleIdentifier: kimiCodeBundleID)
            .first(where: { !$0.isTerminated })
        app?.unhide()
        if #available(macOS 14, *) {
            NSApp.yieldActivation(toApplicationWithBundleIdentifier: kimiCodeBundleID)
        }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        configuration.hides = false
        configuration.createsNewApplicationInstance = false
        configuration.allowsRunningApplicationSubstitution = false
        let precise = prefersKimiDesktopSessionNavigation()
        if precise && app == nil { configuration.arguments = KimiDesktopNavigation.launchArguments }
        // A running app is never restarted without explicit confirmation.
        NSWorkspace.shared.openApplication(at: applicationURL, configuration: configuration) { opened, error in
            DispatchQueue.main.async {
                if error == nil, let opened {
                    guard precise, let sessionId, KimiWebInstance.validID(sessionId) else {
                        resolvingKimi = false
                        return
                    }
                    let pid = opened.processIdentifier
                    DispatchQueue.global(qos: .userInitiated).async {
                        let result = KimiDesktopNavigation.sessionResult(sessionId, pid: pid,
                            applicationURL: applicationURL, waitForLaunch: app == nil)
                        DispatchQueue.main.async {
                            if result == .opened {
                                resolvingKimi = false
                            } else {
                                presentKimiRecovery(applicationURL: applicationURL, sessionId: sessionId,
                                    canRestart: app != nil && result == .connectionUnavailable)
                            }
                        }
                    }
                } else {
                    openKimiWebOrHost(sessionId: sessionId)
                }
            }
        }
    }

    private static func presentKimiRecovery(applicationURL: URL, sessionId: String, canRestart: Bool) {
        let workspaceURL = kimiWorkspaceURL(sessionId: sessionId, applicationURL: applicationURL)
        let actions = KimiDesktopNavigation.recoveryActions(canRestart: canRestart,
                                                            workspaceAvailable: workspaceURL != nil)
        let alert = NSAlert()
        alert.messageText = "未能打开指定 Kimi 会话"
        alert.informativeText = canRestart
            ? "首次使用精确跳转时，需要重新启动 Kimi Code 才能建立本机连接。重新启动会关闭当前 Kimi Code 窗口。"
            : "本机连接不可用、会话不存在或当前 Kimi Code 版本不兼容。"
        if workspaceURL != nil {
            alert.informativeText += "也可以改为打开该会话所在的工作区（新对话）。"
        }
        for action in actions {
            switch action {
            case .restart: alert.addButton(withTitle: "重新启动并打开会话")
            case .workspace: alert.addButton(withTitle: "打开工作区（新对话）")
            case .cancel: alert.addButton(withTitle: "取消")
            }
        }
        NSApp.activate(ignoringOtherApps: true)
        let index = alert.runModal().rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue
        guard actions.indices.contains(index) else {
            resolvingKimi = false
            return
        }
        switch actions[index] {
        case .restart:
            restartKimiForSession(applicationURL: applicationURL, sessionId: sessionId)
        case .workspace:
            guard let workspaceURL else {
                resolvingKimi = false
                return
            }
            openKimiWorkspace(workspaceURL, applicationURL: applicationURL) {
                resolvingKimi = false
                explain("无法打开 Kimi 工作区", detail: "请直接在 Kimi Code 中选择该工作区和会话。")
            }
        case .cancel:
            resolvingKimi = false
        }
    }

    private static func restartKimiForSession(applicationURL: URL, sessionId: String) {
        let app = NSRunningApplication.runningApplications(withBundleIdentifier: kimiCodeBundleID)
            .first(where: { !$0.isTerminated })
        guard let app else {
            openKimiApplication(applicationURL, sessionId: sessionId)
            return
        }
        guard app.terminate() else {
            resolvingKimi = false
            explain("无法重新启动 Kimi Code", detail: "请先退出 Kimi Code，再从灵眸打开这条会话。")
            return
        }
        DispatchQueue.global(qos: .userInitiated).async {
            let deadline = Date().addingTimeInterval(8)
            while !app.isTerminated && Date() < deadline {
                Thread.sleep(forTimeInterval: 0.1)
            }
            DispatchQueue.main.async {
                guard app.isTerminated else {
                    resolvingKimi = false
                    explain("Kimi Code 尚未退出", detail: "请先手动退出 Kimi Code，再从灵眸打开这条会话。")
                    return
                }
                openKimiApplication(applicationURL, sessionId: sessionId)
            }
        }
    }

    private static func kimiWorkspaceURL(sessionId: String, applicationURL: URL) -> URL? {
        guard kimiCodeSupportsWorkspaceDeepLink(applicationURL),
              let root = kimiSessionWorkspace(sessionId)
        else { return nil }
        return kimiWorkspaceDeepLink(root: root)
    }

    /// Kimi Code 1.1.0 added kimi-code://open?root=<abs path> (validated by the app).
    private static func kimiCodeSupportsWorkspaceDeepLink(_ applicationURL: URL) -> Bool {
        guard let version = Bundle(url: applicationURL)?
            .infoDictionary?["CFBundleShortVersionString"] as? String
        else { return false }
        let parts = version.split(separator: ".").compactMap { Int($0) }
        return parts.count >= 2 && (parts[0] > 1 || (parts[0] == 1 && parts[1] >= 1))
    }

    private static func kimiWorkspaceDeepLink(root: String) -> URL? {
        var components = URLComponents()
        components.scheme = "kimi-code"
        components.host = "open"
        components.queryItems = [URLQueryItem(name: "root", value: root)]
        return components.url
    }

    /// A session row carries its directory name under ~/.kimi-code/sessions/<group>/;
    /// state.json records the workspace as cwd/workDir. The deep link can only use
    /// a workspace that still exists.
    private static func kimiSessionWorkspace(_ sessionId: String) -> String? {
        guard KimiWebInstance.validID(sessionId) else { return nil }
        let root = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".kimi-code/sessions")
        guard let groups = try? FileManager.default.contentsOfDirectory(atPath: root.path)
        else { return nil }
        for group in groups {
            let state = root.appendingPathComponent(group)
                .appendingPathComponent(sessionId).appendingPathComponent("state.json")
            guard let data = FileManager.default.contents(atPath: state.path),
                let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
            else { continue }
            for key in ["cwd", "workDir"] {
                guard let dir = object[key] as? String, dir.hasPrefix("/"),
                    !dir.contains("\0"), FileManager.default.fileExists(atPath: dir)
                else { continue }
                return dir
            }
        }
        return nil
    }

    private static func openKimiWebOrHost(sessionId: String?) {
        DispatchQueue.global(qos: .userInitiated).async {
            let resolution = KimiWebResolver().resolve(sessionId: sessionId)
            DispatchQueue.main.async {
                resolvingKimi = false
                if let destination = resolution.direct {
                    openKimiPage(destination.url)
                    return
                }
                if resolution.candidates.isEmpty && !resolution.unavailable {
                    _ = openHost(of: "kimi")
                    return
                }
                let alert = NSAlert()
                alert.messageText = "选择 Kimi 会话的打开位置"
                if resolution.candidates.isEmpty {
                    alert.informativeText = "本机 Kimi 网页服务暂不可用、未授权或无法读取这条会话。请检查原网页服务，或回到宿主终端。"
                } else if resolution.candidates.contains(where: \.confirmed) {
                    alert.informativeText = "这条会话在多个网页服务中打开，请选择要查看的位置。"
                } else {
                    alert.informativeText = sessionId == nil
                        ? "可打开本机 Kimi 网页，或回到宿主终端。"
                        : "尚未确认这条会话的原位置。可在网页查看已有记录，或回到宿主终端。"
                }
                for candidate in resolution.candidates {
                    alert.addButton(withTitle: "\(sessionId == nil ? "打开网页" : "在网页查看") · \(candidate.instance.port)")
                }
                alert.addButton(withTitle: "打开宿主终端")
                alert.addButton(withTitle: "取消")
                NSApp.activate(ignoringOtherApps: true)
                let index = alert.runModal().rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue
                if resolution.candidates.indices.contains(index) {
                    openKimiPage(resolution.candidates[index].url)
                } else if index == resolution.candidates.count {
                    _ = openHost(of: "kimi")
                }
            }
        }
    }

    private static func openKimiPage(_ url: URL) {
        guard let browser = NSWorkspace.shared.urlForApplication(toOpen: url) else {
            explain("无法打开 Kimi 会话", detail: "请先配置默认浏览器。")
            return
        }
        guard prefersBrowserTabReuse() else {
            openInNewBrowserTab(url, browser: browser)
            return
        }
        DispatchQueue.global(qos: .userInitiated).async {
            // 复用失败（浏览器无脚本接口、未授权、超时、窗口序变化）都静默回落
            // 到原有新开标签页路径。
            if BrowserTabScriptRunner.reuse(url: url, browser: browser) { return }
            DispatchQueue.main.async { openInNewBrowserTab(url, browser: browser) }
        }
    }

    private static func openInNewBrowserTab(_ url: URL, browser: URL) {
        if openInDefaultChromiumProfile(url, browser: browser) { return }
        if #available(macOS 14, *), let bundleID = Bundle(url: browser)?.bundleIdentifier {
            NSApp.yieldActivation(toApplicationWithBundleIdentifier: bundleID)
        }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        configuration.createsNewApplicationInstance = false
        configuration.allowsRunningApplicationSubstitution = false
        NSWorkspace.shared.open([url], withApplicationAt: browser, configuration: configuration) { app, error in
            if error != nil || app == nil {
                DispatchQueue.main.async {
                    explain("无法打开 Kimi 会话", detail: "请检查默认浏览器和本机 Kimi 网页服务。")
                }
            }
        }
    }

    /// Launch Services can select a headless Chrome instance created by developer
    /// tools. Chromium's normal executable forwards URLs to its existing default
    /// profile through ProcessSingleton, without Apple Events automation access.
    private static func openInDefaultChromiumProfile(_ url: URL, browser: URL) -> Bool {
        guard let bundle = Bundle(url: browser),
              let bundleID = bundle.bundleIdentifier,
              ["com.google.Chrome", "com.microsoft.edgemac", "org.chromium.Chromium"].contains(bundleID),
              let executable = bundle.executableURL else { return false }
        let apps = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
        guard apps.count > 1 else { return false }
        let pids = Set(apps.map(\.processIdentifier))
        let lines = psLines().filter { pids.contains($0.pid) }.map { (pid: $0.pid, args: $0.args) }
        guard let pid = defaultChromiumProfilePID(lines), let app = apps.first(where: { $0.processIdentifier == pid }) else {
            return false
        }
        let process = Process()
        process.executableURL = executable
        process.arguments = [url.absoluteString]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        process.terminationHandler = { task in
            if task.terminationStatus != 0 {
                DispatchQueue.main.async {
                    explain("无法打开 Kimi 会话", detail: "请从默认浏览器打开本机 Kimi 网页后重试。")
                }
            }
        }
        do { try process.run() } catch { return false }
        app.unhide()
        _ = requestActivation(app)
        return true
    }

    static func defaultChromiumProfilePID(_ lines: [(pid: Int32, args: String)]) -> Int32? {
        func flags(_ args: String) -> [Substring] { args.split(whereSeparator: \.isWhitespace) }
        func headless(_ args: String) -> Bool {
            flags(args).contains { $0 == "--headless" || $0.hasPrefix("--headless=") }
        }
        guard lines.contains(where: { headless($0.args) }) else { return nil }
        let visible = lines.filter { !headless($0.args) }
        guard visible.count == 1,
              !flags(visible[0].args).contains(where: {
                  $0 == "--user-data-dir" || $0.hasPrefix("--user-data-dir=")
                      || $0 == "--profile-directory" || $0.hasPrefix("--profile-directory=")
              }) else { return nil }
        return visible[0].pid
    }

    private static func openCodexConversation(_ url: URL) {
        let app = NSRunningApplication.runningApplications(withBundleIdentifier: "com.openai.codex").first
        let applicationURL = app?.bundleURL
            ?? NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.openai.codex")
        guard let applicationURL else {
            openDestination(forToolKey: "codex-ide")
            return
        }
        app?.unhide()
        if #available(macOS 14, *) {
            NSApp.yieldActivation(toApplicationWithBundleIdentifier: "com.openai.codex")
        }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        configuration.createsNewApplicationInstance = false
        configuration.allowsRunningApplicationSubstitution = false
        NSWorkspace.shared.open([url], withApplicationAt: applicationURL, configuration: configuration) { _, error in
            if error != nil { openDestination(forToolKey: "codex-ide") }
        }
    }

    /// Returns whether a destination was found; openApplication reports asynchronous failures.
    private static func activateRunningApp(bundleID: String, named names: [String]) -> Bool {
        let running = NSWorkspace.shared.runningApplications.filter { !$0.isTerminated }
        guard let app = running.first(where: { $0.bundleIdentifier == bundleID }) ?? running.first(where: {
            $0.activationPolicy == .regular && names.contains($0.localizedName ?? "")
        }) else { return false }
        activate(app)
        return true
    }

    private static func activate(_ app: NSRunningApplication) {
        app.unhide()
        if #available(macOS 14, *) { NSApp.yieldActivation(to: app) }
        if let url = app.bundleURL {
            // Ask the app to restore its window, including a minimized last window.
            // Process activation alone does not send the standard reopen event.
            openApplication(at: url, fallback: app)
        } else if !requestActivation(app) {
            explain("无法将应用切到前台", detail: "请从程序坞打开原应用后重试。")
        }
    }

    private static func requestActivation(_ app: NSRunningApplication) -> Bool {
        if #available(macOS 14, *) {
            NSApp.yieldActivation(to: app)
            return app.activate(from: .current, options: [.activateAllWindows])
        }
        return app.activate(options: [.activateAllWindows, .activateIgnoringOtherApps])
    }

    private static func openApplication(bundleID: String?, path: String) {
        let url = FileManager.default.fileExists(atPath: path) ? URL(fileURLWithPath: path)
            : bundleID.flatMap { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) }
        guard let url else {
            explain("没有找到对应应用", detail: "请先安装或打开原工具，再查看任务。")
            return
        }
        if #available(macOS 14, *), let bundleID {
            NSApp.yieldActivation(toApplicationWithBundleIdentifier: bundleID)
        }
        openApplication(at: url)
    }

    private static func openApplication(at url: URL, fallback: NSRunningApplication? = nil,
                                        onFailure: (() -> Void)? = nil) {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        configuration.hides = false
        configuration.createsNewApplicationInstance = false
        configuration.allowsRunningApplicationSubstitution = false
        NSWorkspace.shared.openApplication(at: url, configuration: configuration) { app, error in
            DispatchQueue.main.async {
                if error != nil || app == nil {
                    if let fallback, requestActivation(fallback) { return }
                    if let onFailure {
                        onFailure()
                    } else {
                        explain("应用打开失败", detail: "请从访达打开原应用后重试。")
                    }
                }
            }
        }
    }

    /// Hermes Desktop 不装在 /Applications：hermes-agent 把按架构发布的 app
    /// 放在 ~/.hermes 下，/Applications/Hermes.app 只是同名安装器。
    private static func hermesDesktopAppPath() -> String {
        let release = NSHomeDirectory() + "/.hermes/hermes-agent/apps/desktop/release"
        let macDirs = (try? FileManager.default.contentsOfDirectory(atPath: release))?
            .filter { $0.hasPrefix("mac-") }.sorted() ?? []
        for dir in macDirs
        where FileManager.default.fileExists(atPath: release + "/" + dir + "/Hermes.app") {
            return release + "/" + dir + "/Hermes.app"
        }
        return release + "/mac-arm64/Hermes.app"
    }

    /// Multiple CLI processes in one GUI app still cannot identify that app's terminal window.
    private static func openHost(of name: String, excluding: [String] = [], reportMissing: Bool = true) -> Bool {
        let lines = psLines()
        let kimiWebPIDs: Set<Int32> = name == "kimi" ? Set(KimiWebInstance.discover(
            home: FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".kimi-code")
        ).map(\.pid)) : []
        let appByPID = Dictionary(NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular }
            .map { ($0.processIdentifier, $0) }, uniquingKeysWith: { first, _ in first })
        let parents = Dictionary(lines.map { ($0.pid, $0.ppid) }, uniquingKeysWith: { first, _ in first })
        var hosts: [pid_t: Int] = [:]
        for line in lines where matches(line.args, name: name, excluding: excluding) || kimiWebPIDs.contains(line.pid) {
            var cursor = line.ppid
            var seen = Set<pid_t>()
            while cursor > 1 && seen.insert(cursor).inserted {
                if appByPID[cursor] != nil { hosts[cursor, default: 0] += 1; break }
                cursor = parents[cursor] ?? 0
            }
        }
        let candidates = hosts.keys.sorted().compactMap { pid -> (NSRunningApplication, Int)? in
            appByPID[pid].map { ($0, hosts[pid] ?? 1) }
        }
        guard let first = candidates.first else {
            if reportMissing {
                explain("未找到这个任务的宿主", detail: "原终端可能已退出，或会话运行在 tmux／后台服务中。请手动回到原工具。")
            }
            return false
        }
        if candidates.count == 1 { activate(first.0); return true }
        let alert = NSAlert()
        alert.messageText = "选择要打开的宿主应用"
        alert.informativeText = "检测到多个运行中的会话。目前可以打开宿主应用，具体终端窗口或标签需要在应用中选择。"
        for (app, count) in candidates {
            alert.addButton(withTitle: "\(app.localizedName ?? "终端") · \(count) 个会话")
        }
        alert.addButton(withTitle: "取消")
        NSApp.activate(ignoringOtherApps: true)
        let index = alert.runModal().rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue
        if candidates.indices.contains(index) { activate(candidates[index].0) }
        return true
    }

    static func matches(_ args: String, name: String, excluding: [String] = []) -> Bool {
        guard !excluding.contains(where: args.contains) else { return false }
        var tokens = args.split(whereSeparator: \.isWhitespace).map(String.init)
        while let first = tokens.first, first.contains("=") && !first.hasPrefix("/") { tokens.removeFirst() }
        guard let executable = tokens.first else { return false }
        let names = name == "kimi" ? ["kimi", "kimi-code"] : [name]
        let basename = URL(fileURLWithPath: executable).lastPathComponent
        if names.contains(basename) { return true }
        let interpreters = ["python", "python3", "python3.11", "python3.12", "python3.13", "python3.14", "node", "bun"]
        guard interpreters.contains(basename), tokens.count > 1 else { return false }
        if names.contains(URL(fileURLWithPath: tokens[1]).lastPathComponent) { return true }
        return name == "hermes" && tokens.count > 2 && tokens[1] == "-m"
            && (tokens[2] == "hermes_cli" || tokens[2].hasPrefix("hermes_cli."))
    }

    private static func psLines() -> [(pid: pid_t, ppid: pid_t, args: String)] {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/ps")
        process.arguments = ["-eo", "pid=,ppid=,args="]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return [] }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return String(decoding: data, as: UTF8.self).split(whereSeparator: \.isNewline).compactMap { row in
            let fields = row.split(separator: " ", maxSplits: 2)
            guard fields.count == 3, let pid = Int32(fields[0]), let parent = Int32(fields[1]) else { return nil }
            return (pid, parent, String(fields[2]))
        }
    }

    private static func explain(_ title: String, detail: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = detail
        alert.addButton(withTitle: "知道了")
        NSApp.activate(ignoringOtherApps: true)
        alert.runModal()
    }
}

/// 通过 osascript 复用默认浏览器里已打开的 Kimi 同源标签页：命中则聚焦并
/// （会话目标时）导航过去，否则返回 false 交给调用方新开标签页。只支持带
/// 标签页脚本接口的浏览器（Chromium 系与 Safari）；授权、超时等一切失败都
/// 走回落，不影响原有路径。运行在后台线程。
private enum BrowserTabScriptRunner {
    private static let chromiumBundleIDs = ["com.google.Chrome", "com.microsoft.edgemac",
                                            "org.chromium.Chromium", "com.brave.Browser"]

    static func reuse(url: URL, browser: URL) -> Bool {
        guard let bundleID = Bundle(url: browser)?.bundleIdentifier,
            // 浏览器没在运行就没有可复用的标签页；枚举还会把它冷启动起来。
            NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
                .contains(where: { !$0.isTerminated }) else { return false }
        let safari = bundleID == "com.apple.Safari"
        guard safari || chromiumBundleIDs.contains(bundleID) else { return false }
        let fetch = """
        with timeout of 3 seconds
            tell application id "\(bundleID)"
                set out to ""
                set wcount to 0
                repeat with w in windows
                    set wcount to wcount + 1
                    set tcount to 0
                    repeat with t in tabs of w
                        set tcount to tcount + 1
                        try
                            set out to out & wcount & (character id 9) & tcount & (character id 9) & ((URL of t) as text) & linefeed
                        end try
                    end repeat
                end repeat
                return out
            end tell
        end timeout
        """
        guard let output = runScript(fetch) else { return false }
        switch BrowserTabReuse.plan(tabs: BrowserTabReuse.parseTabs(output), target: url) {
        case .newTab: return false
        case let .focus(tab): return act(bundleID: bundleID, safari: safari, tab: tab, navigate: nil)
        case let .navigate(tab, to: target): return act(bundleID: bundleID, safari: safari, tab: tab, navigate: target)
        }
    }

    /// 先核对目标标签页 URL 与枚举时一致：两段脚本之间窗口序变了就放弃复用，
    /// 绝不误碰别的标签页。
    private static func act(bundleID: String, safari: Bool, tab: BrowserTabAddress, navigate: String?) -> Bool {
        let tabRef = "tab \(tab.tabIndex) of window \(tab.windowIndex)"
        var statements = """
        if ((URL of \(tabRef)) as text) is not "\(escape(tab.url))" then return "stale"
        activate
        """
        // 两家浏览器的“置为当前标签”接口不同；导航都是改 tab 的 URL。
        statements += safari ? "\nset current tab of window \(tab.windowIndex) to \(tabRef)"
            : "\nset active tab index of window \(tab.windowIndex) to \(tab.tabIndex)"
        if let navigate {
            statements += "\nset URL of \(tabRef) to \"\(escape(navigate))\""
        }
        statements += """
        \ntry
            set index of window \(tab.windowIndex) to 1
        end try
        return "ok"
        """
        let script = """
        with timeout of 3 seconds
            tell application id "\(bundleID)"
                \(statements)
            end tell
        end timeout
        """
        return runScript(script) == "ok"
    }

    private static func escape(_ value: String) -> String {
        value.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
    }

    /// 运行一段 osascript；脚本内部 3 秒超时，进程级 5 秒强杀，任何失败返回 nil。
    private static func runScript(_ source: String) -> String? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = ["-e", source]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return nil }
        let timeout = DispatchWorkItem { if process.isRunning { kill(process.processIdentifier, SIGKILL) } }
        DispatchQueue.global().asyncAfter(deadline: .now() + 5, execute: timeout)
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        timeout.cancel()
        guard process.terminationStatus == 0 else { return nil }
        return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
