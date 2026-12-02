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
