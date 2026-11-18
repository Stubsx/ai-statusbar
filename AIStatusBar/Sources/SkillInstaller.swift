import Cocoa

enum SkillInstallerError: Error {
    case invalidBundle
    case invalidVersion
}

enum SkillInstaller {
    static let skillName = "lingmou-data"

    static func installBundledSkill() {
        guard let resourceURL = Bundle.main.resourceURL else { return }
        let homeDirectory = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
        DispatchQueue.global(qos: .utility).async {
            do {
                try sync(resourceURL: resourceURL, homeDirectory: homeDirectory)
            } catch {
                NSLog("灵眸：本地数据 skill 安装失败：\(error.localizedDescription)")
            }
        }
    }

    static func sync(resourceURL: URL, homeDirectory: URL) throws {
        let source = resourceURL.appendingPathComponent("Skills/\(skillName)", isDirectory: true)
        let skillsDirectory = homeDirectory.appendingPathComponent(".agents/skills", isDirectory: true)
        let destination = skillsDirectory.appendingPathComponent(skillName, isDirectory: true)
        let manager = FileManager.default

        let bundledVersion = try version(at: source)
        if try shouldInstall(source: source, destination: destination, bundledVersion: bundledVersion) {
            try manager.createDirectory(at: skillsDirectory, withIntermediateDirectories: true)
            let staging = skillsDirectory.appendingPathComponent(
                ".\(skillName).installing-\(UUID().uuidString)", isDirectory: true)
            let backup = skillsDirectory.appendingPathComponent(
                ".\(skillName).backup-\(UUID().uuidString)", isDirectory: true)
            defer {
                try? manager.removeItem(at: staging)
                try? manager.removeItem(at: backup)
            }
            try manager.copyItem(at: source, to: staging)
            try validateSkill(at: staging)
            var movedExisting = false
            do {
                if manager.fileExists(atPath: destination.path) {
                    try manager.moveItem(at: destination, to: backup)
                    movedExisting = true
                }
                try manager.moveItem(at: staging, to: destination)
            } catch {
                try? manager.removeItem(at: destination)
                if movedExisting { try? manager.moveItem(at: backup, to: destination) }
                throw error
            }
        }

        let executable = destination.appendingPathComponent("scripts/lingmou-data")
        try validateSkill(at: destination)
        try manager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable.path)
        try installCommandLink(executable: executable, homeDirectory: homeDirectory)
    }

    private static func shouldInstall(source: URL, destination: URL, bundledVersion: [Int]) throws -> Bool {
        let manager = FileManager.default
        guard manager.fileExists(atPath: destination.path) else { return true }
        guard let installedVersion = try? version(at: destination) else { return true }
        if installedVersion != bundledVersion {
            return installedVersion.lexicographicallyPrecedes(bundledVersion)
        }
        do {
            try validateSkill(at: destination)
            return false
        } catch {
            return true
        }
    }

    private static func version(at skill: URL) throws -> [Int] {
        try validateSkill(at: skill)
        let value = try String(contentsOf: skill.appendingPathComponent("VERSION"), encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let pieces = value.split(separator: ".", omittingEmptySubsequences: false)
        guard pieces.count == 3 else { throw SkillInstallerError.invalidVersion }
        let numbers = pieces.compactMap { Int($0) }
        guard numbers.count == 3, numbers.allSatisfy({ $0 >= 0 }) else {
            throw SkillInstallerError.invalidVersion
        }
        return numbers
    }

    private static func validateSkill(at skill: URL) throws {
        let manager = FileManager.default
        let required = ["SKILL.md", "CHANGELOG.md", "VERSION", "scripts/lingmou-data"]
        for path in required {
            var isDirectory: ObjCBool = false
            guard manager.fileExists(atPath: skill.appendingPathComponent(path).path, isDirectory: &isDirectory),
                  !isDirectory.boolValue
            else { throw SkillInstallerError.invalidBundle }
        }
    }

    private static func installCommandLink(executable: URL, homeDirectory: URL) throws {
        let manager = FileManager.default
        let binDirectory = homeDirectory.appendingPathComponent(".local/bin", isDirectory: true)
        try manager.createDirectory(at: binDirectory, withIntermediateDirectories: true)
        let link = binDirectory.appendingPathComponent("lingmou-data")
        if manager.fileExists(atPath: link.path) {
            guard let target = try? manager.destinationOfSymbolicLink(atPath: link.path),
                  URL(fileURLWithPath: target, relativeTo: link.deletingLastPathComponent())
                    .standardizedFileURL.path == executable.standardizedFileURL.path
            else { return }
            return
        }
        try manager.createSymbolicLink(atPath: link.path, withDestinationPath: executable.path)
    }
}
