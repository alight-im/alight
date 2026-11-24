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
    #expect(destination.swiftPMFlags == [
      "-Xswiftc", "-target", "-Xswiftc", "arm64-apple-ios26.2-simulator",
    ])
  }

  @Test func genericDestination() throws {
    let destination = try Destination(specifier: "generic/platform=iOS")
    #expect(destination.generic)
    #expect(destination.platform == .iOS)
    #expect(destination.swiftPMFlags == [
      "-Xswiftc", "-target", "-Xswiftc", "arm64-apple-ios27.0",
    ])
  }

  @Test func macCatalystVariantBuildsForTheMacABI() throws {
    let destination = try Destination(specifier: "platform=macOS,variant=Mac Catalyst")
    #expect(destination.platform == .macCatalyst)
    // A Catalyst build compiles for the Mac ABI of iOS: neither the plain
    // Mac nor a device build.
    let flags = destination.swiftPMFlags
    #expect(flags.contains("arm64-apple-ios\(destination.osVersion)-macabi"))
    #expect(flags != (try Destination(specifier: "platform=macOS").swiftPMFlags))
    #expect(flags != (try Destination(specifier: "generic/platform=iOS").swiftPMFlags))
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
