import Foundation
import Testing
@testable import KCodeCore

@Suite("xcodebuild argument parsing")
struct XcodebuildRequestTests {
  @Test func fullBuildInvocation() throws {
    let request = try XcodebuildRequest(arguments: [
      "-project", "App.xcodeproj",
      "-scheme", "App",
      "-configuration", "Release",
      "-destination", "platform=iOS Simulator,name=iPhone 17",
      "-derivedDataPath", "/tmp/DerivedData",
      "CODE_SIGNING_ALLOWED=NO",
      "build",
    ])
    #expect(request.action == .build)
    // `-project` resolves to the directory that would hold the package.
    #expect(
      request.package?.standardized.path
        == URL(fileURLWithPath: FileManager.default.currentDirectoryPath).standardized.path
    )
    #expect(request.scheme == "App")
    #expect(request.configuration == .release)
    #expect(request.destination?.platform == .iOSSimulator)
    #expect(request.derivedData == URL(fileURLWithPath: "/tmp/DerivedData"))
    #expect(request.settings["CODE_SIGNING_ALLOWED"] == "NO")
  }

  @Test func projectResolvesToContainingDirectory() throws {
    let request = try XcodebuildRequest(arguments: [
      "-project", "/tmp/Foo/Foo.xcodeproj", "-scheme", "Foo",
    ])
    #expect(request.package?.standardized.path == URL(fileURLWithPath: "/tmp/Foo").standardized.path)
  }

  @Test func testActionWithOnlyTesting() throws {
    let request = try XcodebuildRequest(arguments: [
      "test", "-only-testing:KCodeCoreTests/DestinationTests",
      "-only-testing:KCodeCoreTests/FrameworkAliasesTests",
    ])
    #expect(request.action == .test)
    #expect(request.testFilter == "KCodeCoreTests/DestinationTests|KCodeCoreTests/FrameworkAliasesTests")
  }

  @Test func listVersionSettings() throws {
    #expect(try XcodebuildRequest(arguments: ["-list"]).action == .list)
    #expect(try XcodebuildRequest(arguments: ["-version"]).action == .version)
    #expect(try XcodebuildRequest(arguments: ["-showBuildSettings"]).action == .showBuildSettings)
  }

  @Test func unsupportedActions() {
    for action in ["archive", "analyze", "exportArchive"] {
      #expect(throws: KCodeError.self) {
        try XcodebuildRequest(arguments: [action])
      }
    }
  }

  @Test func unknownFlagsAreRecordedNotFatal() throws {
    let request = try XcodebuildRequest(arguments: [
      "-futureFlag", "-parallel-testing-worker-count", "8", "build",
    ])
    #expect(request.settings["-futureFlag"] == "YES")
    #expect(request.settings["-parallel-testing-worker-count"] == "8")
  }

  @Test func kiosAliasingDefaultsOnAndSettingsCanDisable() throws {
    var request = BuildRequest(package: URL(fileURLWithPath: "/tmp/p"))
    #expect(request.kiosAliasing)
    let compat = try XcodebuildRequest(arguments: ["ENABLE_KIOS_ALIASING=NO"])
    request = compat.buildRequest(defaultPackage: URL(fileURLWithPath: "/tmp/p"))
    #expect(!request.kiosAliasing)
  }
}
