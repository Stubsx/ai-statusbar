import Foundation

func expect(_ condition: @autoclosure () throws -> Bool, _ message: String) {
    do {
        if try !condition() {
            FileHandle.standardError.write(Data("FAIL: \(message)\n".utf8))
            exit(1)
        }
    } catch {
        FileHandle.standardError.write(Data("FAIL: \(message): \(error)\n".utf8))
        exit(1)
    }
}

func write(_ value: String, to url: URL) throws {
    try FileManager.default.createDirectory(
        at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try value.write(to: url, atomically: true, encoding: .utf8)
}

func makeBundledSkill(resources: URL, version: String) throws {
    let skill = resources.appendingPathComponent("Skills/lingmou-data")
    try write("skill \(version)", to: skill.appendingPathComponent("SKILL.md"))
    try write("changes", to: skill.appendingPathComponent("CHANGELOG.md"))
    try write(version, to: skill.appendingPathComponent("VERSION"))
    try write("#!/bin/sh\n", to: skill.appendingPathComponent("scripts/lingmou-data"))
}

let root = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
let resources = root.appendingPathComponent("resources")
let home = root.appendingPathComponent("home")
let installed = home.appendingPathComponent(".agents/skills/lingmou-data")
let command = home.appendingPathComponent(".local/bin/lingmou-data")
let manager = FileManager.default

try makeBundledSkill(resources: resources, version: "1.0.0")
try SkillInstaller.sync(resourceURL: resources, homeDirectory: home)
expect(try String(contentsOf: installed.appendingPathComponent("VERSION")) == "1.0.0", "fresh install")
let link = try manager.destinationOfSymbolicLink(atPath: command.path)
expect(link == installed.appendingPathComponent("scripts/lingmou-data").path, "command link")
let attributes = try manager.attributesOfItem(atPath: installed.appendingPathComponent("scripts/lingmou-data").path)
expect((attributes[.posixPermissions] as? Int) == 0o755, "executable permission")

let installedSkill = installed.appendingPathComponent("SKILL.md")
try "local edit".write(to: installedSkill, atomically: true, encoding: .utf8)
try SkillInstaller.sync(resourceURL: resources, homeDirectory: home)
expect(try String(contentsOf: installedSkill) == "local edit", "same version preserves edits")

try makeBundledSkill(resources: resources, version: "1.1.0")
try SkillInstaller.sync(resourceURL: resources, homeDirectory: home)
expect(try String(contentsOf: installed.appendingPathComponent("VERSION")) == "1.1.0", "upgrade")
expect(try String(contentsOf: installedSkill) == "skill 1.1.0", "upgrade replaces managed files")

try makeBundledSkill(resources: resources, version: "1.0.0")
try SkillInstaller.sync(resourceURL: resources, homeDirectory: home)
expect(try String(contentsOf: installed.appendingPathComponent("VERSION")) == "1.1.0", "no downgrade")

let conflictHome = root.appendingPathComponent("conflict-home")
try write("keep", to: conflictHome.appendingPathComponent(".local/bin/lingmou-data"))
try SkillInstaller.sync(resourceURL: resources, homeDirectory: conflictHome)
expect(
    try String(contentsOf: conflictHome.appendingPathComponent(".local/bin/lingmou-data")) == "keep",
    "unrelated command is preserved"
)

try manager.removeItem(at: installed.appendingPathComponent("VERSION"))
try SkillInstaller.sync(resourceURL: resources, homeDirectory: home)
expect(try String(contentsOf: installed.appendingPathComponent("VERSION")) == "1.0.0", "repair invalid install")

print("SkillInstaller tests passed")
