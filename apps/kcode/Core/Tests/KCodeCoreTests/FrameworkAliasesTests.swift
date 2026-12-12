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
    #expect(FrameworkAliases.alias(for: "Speech")?.kiosModule == "KSpeech")
  }

  @Test func applicationServiceAliases() {
    #expect(FrameworkAliases.alias(for: "ActivityKit")?.kiosModule == "KActivityKit")
    #expect(FrameworkAliases.alias(for: "AppIntents")?.kiosModule == "KAppIntents")
    #expect(FrameworkAliases.alias(for: "Charts")?.kiosModule == "KCharts")
    #expect(FrameworkAliases.alias(for: "Combine")?.kiosModule == "KCombine")
    #expect(FrameworkAliases.alias(for: "MapKit")?.kiosModule == "KMapKit")
    #expect(FrameworkAliases.alias(for: "WeatherKit")?.kiosModule == "KWeatherKit")
  }

  @Test func foundationModulesAreNotAliased() {
    // KFoundation replaces the toolchain's Foundation outright; a module
    // alias would point imports at a module that never exists. Replacement
    // Foundation carries a Swift overlay named CoreFoundation, so that
    // platform spelling resolves directly instead of aliasing to the Clang
    // implementation target.
    #expect(FrameworkAliases.alias(for: "Foundation") == nil)
    #expect(FrameworkAliases.alias(for: "CoreFoundation") == nil)
  }

  @Test func aliasesAreUnique() {
    let apple = FrameworkAliases.all.map(\.appleModule)
    #expect(apple.count == Set(apple).count)
    for alias in FrameworkAliases.all {
      #expect(alias.appleModule != alias.kiosModule)
    }
  }

  @Test func swiftPMFlagsArePairs() {
    let aliases = FrameworkAliases.all.filter { $0.isAvailable(on: .macOS) }
    let flags = FrameworkAliases.swiftPMFlags(
      availableModules: Set(FrameworkAliases.all.map(\.kiosModule)), platform: .macOS)
    #expect(flags.count == aliases.count * 4)
    // Each alias contributes `-Xswiftc -module-alias -Xswiftc A=B`.
    for (index, alias) in aliases.enumerated() {
      #expect(flags[index * 4] == "-Xswiftc")
      #expect(flags[index * 4 + 1] == "-module-alias")
      #expect(flags[index * 4 + 3] == "\(alias.appleModule)=\(alias.kiosModule)")
    }
  }

  @Test func aliasesFollowTheDestinationModuleSurface() {
    let modules = Set(FrameworkAliases.all.map(\.kiosModule))
    let mac = FrameworkAliases.swiftPMFlags(availableModules: modules, platform: .macOS)
    #expect(!mac.contains("UIKit=KUIKit"))
    #expect(mac.contains("AppKit=KAppKit"))

    let ios = FrameworkAliases.swiftPMFlags(availableModules: modules, platform: .iOS)
    #expect(ios.contains("UIKit=KUIKit"))
    #expect(!ios.contains("AppKit=KAppKit"))

    let catalyst = FrameworkAliases.swiftPMFlags(availableModules: modules, platform: .macCatalyst)
    #expect(catalyst.contains("UIKit=KUIKit"))
    #expect(!catalyst.contains("AppKit=KAppKit"))

    // Apple's ActivityKit surface is iOS-only even in Catalyst. Keeping the
    // alias out of macOS and Catalyst flags preserves `#if canImport(ActivityKit)`
    // branches in application sources.
    #expect(!mac.contains("ActivityKit=KActivityKit"))
    #expect(ios.contains("ActivityKit=KActivityKit"))
    #expect(!catalyst.contains("ActivityKit=KActivityKit"))
  }

  @Test func flagsOnlyCoverAvailableModules() {
    // An alias for a K module the build cannot see fails the compile, so
    // it must be left out even though aliasing is on.
    let flags = FrameworkAliases.swiftPMFlags(availableModules: ["KwiftUI"])
    #expect(flags == ["-Xswiftc", "-module-alias", "-Xswiftc", "SwiftUI=KwiftUI"])
  }

  @Test func swiftUIIntegrationModulesAreNotAliases() {
    // Apple ships these as real modules. They cannot alias to
    // KAuthenticationServices or KPhotosUI: the compiler rejects two module
    // aliases with the same underlying module, and the framework alias is
    // already present. Kios therefore builds re-export modules of these names.
    #expect(FrameworkAliases.alias(for: "_AuthenticationServices_SwiftUI") == nil)
    #expect(FrameworkAliases.alias(for: "_PhotosUI_SwiftUI") == nil)
  }
}
