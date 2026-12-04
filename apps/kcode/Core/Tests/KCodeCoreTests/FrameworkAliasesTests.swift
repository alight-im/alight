import Testing
@testable import KCodeCore

@Suite("Framework aliases")
struct FrameworkAliasesTests {
  @Test func wellKnownAliases() {
    #expect(FrameworkAliases.alias(for: "SwiftUI")?.kiosModule == "KwiftUI")
    #expect(FrameworkAliases.alias(for: "SwiftData")?.kiosModule == "KwiftData")
    #expect(FrameworkAliases.alias(for: "CloudKit")?.kiosModule == "KCloudKit")
    #expect(FrameworkAliases.alias(for: "UIKit")?.kiosModule == "KUIKit")
    #expect(FrameworkAliases.alias(for: "os")?.kiosModule == "Kos")
    #expect(FrameworkAliases.alias(for: "WebKit")?.kiosModule == "KWebKit")
    #expect(FrameworkAliases.alias(for: "_AuthenticationServices_SwiftUI")?.kiosModule == "KAuthenticationServices")
    #expect(FrameworkAliases.alias(for: "_PhotosUI_SwiftUI")?.kiosModule == "KPhotosUI")
  }

  @Test func foundationIsNotAliased() {
    // KFoundation replaces the toolchain's Foundation outright; a module
    // alias would point imports at a module that never exists.
    #expect(FrameworkAliases.alias(for: "Foundation") == nil)
  }

  @Test func aliasesAreUnique() {
    let apple = FrameworkAliases.all.map(\.appleModule)
    #expect(apple.count == Set(apple).count)
    for alias in FrameworkAliases.all {
      #expect(alias.appleModule != alias.kiosModule)
    }
  }

  @Test func swiftPMFlagsArePairs() {
    let flags = FrameworkAliases.swiftPMFlags(
      availableModules: Set(FrameworkAliases.all.map(\.kiosModule)))
    #expect(flags.count == FrameworkAliases.all.count * 4)
    // Each alias contributes `-Xswiftc -module-alias -Xswiftc A=B`.
    for (index, alias) in FrameworkAliases.all.enumerated() {
      #expect(flags[index * 4] == "-Xswiftc")
      #expect(flags[index * 4 + 1] == "-module-alias")
      #expect(flags[index * 4 + 3] == "\(alias.appleModule)=\(alias.kiosModule)")
    }
  }

  @Test func flagsOnlyCoverAvailableModules() {
    // An alias for a K module the build cannot see fails the compile, so
    // it must be left out even though aliasing is on.
    let flags = FrameworkAliases.swiftPMFlags(availableModules: ["KwiftUI"])
    #expect(flags == ["-Xswiftc", "-module-alias", "-Xswiftc", "SwiftUI=KwiftUI"])
  }

  @Test func swiftUIIntegrationModulesAliasToTheirFrameworks() {
    // Harmony imports Apple's underscore integration modules directly. Kios
    // keeps that API in the integrated framework, so those imports rewrite
    // there whenever the framework module is in the module set.
    let flags = FrameworkAliases.swiftPMFlags(
      availableModules: ["KAuthenticationServices", "KPhotosUI"])
    #expect(flags == [
      "-Xswiftc", "-module-alias", "-Xswiftc",
      "_AuthenticationServices_SwiftUI=KAuthenticationServices",
      "-Xswiftc", "-module-alias", "-Xswiftc",
      "_PhotosUI_SwiftUI=KPhotosUI",
      "-Xswiftc", "-module-alias", "-Xswiftc",
      "AuthenticationServices=KAuthenticationServices",
      "-Xswiftc", "-module-alias", "-Xswiftc",
      "PhotosUI=KPhotosUI",
    ])
  }
}
