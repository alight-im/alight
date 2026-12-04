import Foundation
import Testing
@testable import KCodeCore

@Suite("Derived-data locations")
struct DerivedDataStoreTests {
  @Test func packageDirectoriesAreStableDistinctAndOutsideThePackage() throws {
    let root = FileManager.default.temporaryDirectory
      .appending(path: "kcode-derived-data-\(UUID().uuidString)", directoryHint: .isDirectory)
    let parent = root.appending(path: "source", directoryHint: .isDirectory)
    let package = parent.appending(path: "App", directoryHint: .isDirectory)
    let store = DerivedDataStore(root: root)

    let first = store.directory(for: package)
    let respelled = store.directory(
      for: parent.appending(path: "./App", directoryHint: .isDirectory))
    let other = store.directory(for: parent.appending(path: "Other", directoryHint: .isDirectory))

    #expect(first == respelled)
    #expect(first != other)
    #expect(first.deletingLastPathComponent().standardizedFileURL == root.standardizedFileURL)
    #expect(first.lastPathComponent.hasPrefix("App-"))
    #expect(first.standardizedFileURL != package.appending(path: ".build").standardizedFileURL)
  }

  @Test func environmentChoosesTheRoot() throws {
    let base = FileManager.default.temporaryDirectory
      .appending(path: "kcode-derived-env-\(UUID().uuidString)", directoryHint: .isDirectory)
    let explicit = base.appending(path: "explicit", directoryHint: .isDirectory)
    let home = base.appending(path: "home", directoryHint: .isDirectory)

    #expect(
      DerivedDataStore(environment: ["KCODE_DERIVED_DATA": explicit.path]).root.standardizedFileURL.path
        == explicit.standardizedFileURL.path)
    #expect(
      DerivedDataStore(environment: ["KCODE_HOME": home.path]).root.standardizedFileURL.path
        == home.appending(path: "DerivedData").standardizedFileURL.path)
  }

  @Test func buildTestRunCleanAndPackageCommandsShareThePackageDirectory() throws {
    let root = FileManager.default.temporaryDirectory
      .appending(path: "kcode-derived-commands-\(UUID().uuidString)", directoryHint: .isDirectory)
    let package = root.appending(path: "source/App", directoryHint: .isDirectory)
    let store = DerivedDataStore(root: root)
    let driver = SwiftPMDriver(derivedDataStore: store, console: .quiet)
    let request = BuildRequest(package: package)
    let expected = store.directory(for: package).path

    let commands = try [
      driver.buildCommand(for: request),
      driver.testCommand(for: request),
      driver.runCommand(for: request),
      driver.cleanCommand(for: request),
      driver.packageCommand(["resolve"], for: request),
    ]
    for command in commands {
      guard let option = command.arguments.firstIndex(of: "--scratch-path") else {
        Issue.record("missing --scratch-path in \(command.arguments)")
        continue
      }
      #expect(command.arguments.indices.contains(option + 1))
      #expect(command.arguments[option + 1] == expected)
    }

    let settings = try driver.buildSettings(
      for: request,
      manifest: PackageManifest(name: "App", products: [], targets: [], dependencies: nil))
    #expect(settings.contains { $0.0 == "BUILD_DIR" && $0.1 == expected })
  }

  @Test func explicitDerivedDataStillWins() throws {
    let root = FileManager.default.temporaryDirectory
      .appending(path: "kcode-derived-explicit-\(UUID().uuidString)", directoryHint: .isDirectory)
    var request = BuildRequest(package: root.appending(path: "App", directoryHint: .isDirectory))
    let explicit = root.appending(path: "chosen", directoryHint: .isDirectory)
    request.derivedData = explicit
    let driver = SwiftPMDriver(
      derivedDataStore: DerivedDataStore(root: root.appending(path: "unused", directoryHint: .isDirectory)),
      console: .quiet)

    for command in try [
      driver.buildCommand(for: request),
      driver.cleanCommand(for: request),
    ] {
      guard let option = command.arguments.firstIndex(of: "--scratch-path") else {
        Issue.record("missing --scratch-path in \(command.arguments)")
        continue
      }
      #expect(command.arguments.indices.contains(option + 1))
      #expect(command.arguments[option + 1] == explicit.path)
    }
  }
}
