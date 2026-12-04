import Foundation
import Testing
@testable import KCodeCore

@Suite("Destination parsing")
struct DestinationTests {
  @Test func macOSDestination() throws {
    let destination = try Destination(specifier: "platform=macOS")
    #expect(destination.platform == .macOS)
    #expect(destination.osVersion == "27.0")
    // The host adds no cross-compile flags.
    #expect(destination.swiftPMFlags.isEmpty)
  }

  @Test func iOSSimulatorDestination() throws {
    let destination = try Destination(specifier: "platform=iOS Simulator,name=iPhone 17,OS=26.2")
    #expect(destination.platform == .iOSSimulator)
    #expect(destination.osVersion == "26.2")
    #expect(destination.name == "iPhone 17")
    #expect(destination.swiftPMFlags == ["--triple", "arm64-apple-ios26.2-simulator"])
    #expect(destination.iOSFamilySwiftPMFlags.contains("-enable-cross-import-overlays"))
    #expect(destination.iOSFamilySwiftPMFlags.contains("-lc++"))
  }

  @Test func genericDestination() throws {
    let destination = try Destination(specifier: "generic/platform=iOS")
    #expect(destination.generic)
    #expect(destination.platform == .iOS)
    #expect(destination.swiftPMFlags == ["--triple", "arm64-apple-ios27.0"])
  }

  @Test func macCatalystVariantBuildsForTheMacABI() throws {
    let destination = try Destination(specifier: "platform=macOS,variant=Mac Catalyst")
    #expect(destination.platform == .macCatalyst)
    // A Catalyst build compiles for the Mac ABI of iOS: neither the plain
    // Mac nor a device build.
    let flags = destination.swiftPMFlags
    #expect(flags.contains("arm64-apple-ios\(destination.osVersion)-macabi"))
    #expect(destination.iOSFamilySwiftPMFlags.contains("-enable-cross-import-overlays"))
    #expect(destination.iOSFamilySwiftPMFlags.contains("-lc++"))
    #expect(flags != (try Destination(specifier: "platform=macOS").swiftPMFlags))
    #expect(flags != (try Destination(specifier: "generic/platform=iOS").swiftPMFlags))
  }

  @Test func nonIOSFamilyTripleAddsNoExtras() throws {
    let destination = try Destination(specifier: "platform=tvOS")
    #expect(destination.swiftPMFlags == ["--triple", "arm64-apple-tvos27.0"])
    // tvOS is not an iOS runtime: no cross-import overlays, no C++ runtime.
    #expect(destination.iOSFamilySwiftPMFlags.isEmpty)
  }

  @Test func explicitArchitectureIsPartOfTheTriple() throws {
    let simulator = try Destination(specifier: "platform=iOS Simulator,arch=x86_64")
    #expect(simulator.swiftPMFlags == ["--triple", "x86_64-apple-ios27.0-simulator"])
    #expect(simulator.iOSFamilySwiftPMFlags.contains("-enable-cross-import-overlays"))
    let mac = try Destination(specifier: "platform=macOS,arch=x86_64")
    #expect(mac.swiftPMFlags == ["--triple", "x86_64-apple-macosx27.0"])
    #expect(mac.iOSFamilySwiftPMFlags.isEmpty)
  }

  @Test func buildCommandPlansTheWholePackageForTheDestination() throws {
    var request = BuildRequest(package: URL(fileURLWithPath: "/tmp/p"))
    request.destination = try Destination(specifier: "platform=macOS,variant=Mac Catalyst")
    let command = try SwiftPMDriver(console: .quiet).buildCommand(for: request)
    #expect(command.arguments.contains("--triple"))
    #expect(command.arguments.contains("arm64-apple-ios27.0-macabi"))
    #expect(command.arguments.contains("-enable-cross-import-overlays"))
    #expect(command.arguments.contains("-lc++"))
    #expect(!command.arguments.contains("-target"))
  }

  @Test func buildSettingsTripleIncludesTheExplicitArchitecture() throws {
    var request = BuildRequest(package: URL(fileURLWithPath: "/tmp/p"))
    request.destination = try Destination(specifier: "platform=macOS,arch=x86_64")
    let settings = try SwiftPMDriver(console: .quiet).buildSettings(
      for: request,
      manifest: PackageManifest(name: "P", products: [], targets: [], dependencies: nil))
    #expect(settings.contains { setting in
      setting.0 == "TARGET_TRIPLE" && setting.1 == "x86_64-apple-macosx27.0"
    })
  }

  @Test func macOSVariantIsThePlainMac() throws {
    let destination = try Destination(specifier: "platform=macOS,variant=macOS")
    #expect(destination == (try Destination(specifier: "platform=macOS")))
  }

  @Test func catalystShorthandMatchesTheVariantSpelling() throws {
    let shorthand = try Destination(specifier: "platform=Mac Catalyst")
    #expect(shorthand == (try Destination(specifier: "platform=macOS,variant=Mac Catalyst")))
  }

  @Test func variantOfAnotherPlatformThrows() {
    #expect(throws: KCodeError.self) {
      try Destination(specifier: "platform=iOS,variant=Mac Catalyst")
    }
    #expect(throws: KCodeError.self) {
      try Destination(specifier: "platform=macOS,variant=DriverKit")
    }
  }

  @Test func missingPlatformThrows() {
    #expect(throws: KCodeError.self) {
      try Destination(specifier: "name=iPhone 17")
    }
  }

  @Test func unknownPlatformThrows() {
    #expect(throws: KCodeError.self) {
      try Destination(specifier: "platform=AmigaOS")
    }
  }
}
