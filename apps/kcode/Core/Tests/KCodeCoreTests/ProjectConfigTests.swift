import Foundation
import Testing
@testable import KCodeCore

@Suite("Project config")
struct ProjectConfigTests {
  /// A throwaway package directory.
  func package(withConfig config: String? = nil) throws -> URL {
    let url = FileManager.default.temporaryDirectory
      .appending(path: "kcode-config-\(UUID().uuidString)", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    FileManager.default.createFile(
      atPath: url.appending(path: "Package.swift").path, contents: Data("// test\n".utf8))
    if let config {
      try Data(config.utf8).write(to: url.appending(path: ProjectConfig.fileName))
    }
    return url
  }

  @Test func noConfigMeansNone() throws {
    let package = try package()
    #expect(try ProjectConfig.load(for: package) == nil)
  }

  @Test func appliesOnlyUnsetFields() throws {
    let package = try package(withConfig: """
      <?xml version="1.0" encoding="UTF-8"?>
      <klist version="1">
      <dict>
          <string key="Toolchain">pinned</string>
          <string key="SDK">kios</string>
          <string key="Scheme">App</string>
          <string key="Configuration">Release</string>
          <string key="Destination">platform=iOS</string>
          <string key="KiosModules">/opt/kmodules</string>
          <string key="KiOSTree">/opt/kios</string>
          <dict key="Aliases">
              <string key="Combine">Kombine</string>
          </dict>
          <array key="ExtraSwiftFlags">
              <string>-warnings-as-errors</string>
          </array>
      </dict>
      </klist>
      """)
    let config = try #require(try ProjectConfig.load(for: package))
    #expect(config.toolchain == "pinned")
    #expect(config.scheme == "App")
    #expect(config.kiosTree == "/opt/kios")
    #expect(config.aliases == ["Combine": "Kombine"])
    #expect(config.extraSwiftFlags == ["-warnings-as-errors"])

    // The command line wins: only unset fields take config values.
    var request = BuildRequest(package: package)
    request.toolchain = "cli-choice"
    try config.apply(to: &request)
    #expect(request.toolchain == "cli-choice")
    #expect(request.sdk == "kios")
    #expect(request.destination?.platform.rawValue == "iOS")
    #expect(request.kiosModules?.path == "/opt/kmodules")
    #expect(request.customAliases == ["Combine": "Kombine"])
    #expect(request.extraSwiftFlags == ["-warnings-as-errors"])
  }

  @Test func driverConfiguredAppliesAndToleratesMissing() throws {
    let package = try package()
    let driver = SwiftPMDriver(console: .quiet)
    var request = BuildRequest(package: package)
    request = try driver.configured(request)
    #expect(request.toolchain == nil)
  }

  @Test func customAliasesJoinEmission() throws {
    let flags = FrameworkAliases.swiftPMFlags(
      availableModules: ["Kombine", "KwiftUI"],
      extra: ["Combine": "Kombine", "SpriteKit": "KSpriteKit"])
    #expect(flags.contains("Combine=Kombine"))
    #expect(flags.contains("SwiftUI=KwiftUI"))
    // An unresolvable custom target is skipped like any table entry.
    #expect(!flags.contains("SpriteKit=KSpriteKit"))
  }
}
