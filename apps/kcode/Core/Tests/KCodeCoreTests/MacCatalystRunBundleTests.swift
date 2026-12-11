import Foundation
import Testing
@testable import KCodeCore

/// A scratch directory inside this package's build output. The system
/// temporary directory is behind a symbolic link on some hosts, while the
/// bundle installer deliberately refuses to write through one.
private func scratchRoot(_ name: String) -> URL {
  URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent()
    .deletingLastPathComponent()
    .deletingLastPathComponent()
    .appending(path: ".build/\(name)-\(UUID().uuidString)", directoryHint: .isDirectory)
}

/// Whether an existing path reaches its location through a symbolic link.
/// The test suite cannot create links, but some hosts already expose their
/// temporary directory through one; that host-provided shape is enough for
/// the refusal test.
private func hasSymbolicLinkComponent(in url: URL) throws -> Bool {
  var component = url.standardizedFileURL
  for _ in 0..<max(1, component.pathComponents.count) {
    let values = try component.resourceValues(forKeys: [.isSymbolicLinkKey])
    if values.isSymbolicLink == true { return true }
    component = component.deletingLastPathComponent()
  }
  return false
}

@Suite("Mac Catalyst run bundle")
struct MacCatalystRunBundleTests {
  @Test func runPlanBuildsThenStartsTheBundledExecutable() async throws {
    let root = FileManager.default.temporaryDirectory
      .appending(path: "kcode-catalyst-plan-\(UUID().uuidString)", directoryHint: .isDirectory)
    var request = BuildRequest(package: root.appending(path: "App", directoryHint: .isDirectory))
    request.destination = try Destination(specifier: "platform=macOS,variant=Mac Catalyst")
    request.product = "Harmony"
    request.derivedData = root.appending(path: "derived", directoryHint: .isDirectory)

    let plan = try SwiftPMDriver(console: .quiet).macCatalystRunPlan(
      for: request, arguments: ["--inspect"])

    #expect(plan.executableName == "Harmony")
    #expect(plan.buildCommand.arguments.first == "build")
    #expect(plan.buildCommand.arguments.contains("--product"))
    #expect(plan.buildCommand.arguments.contains("--triple"))
    #expect(plan.buildCommand.arguments.contains(request.destination?.targetTriple ?? ""))
    let bundle = request.derivedData?
      .appending(path: "Applications/Harmony.app", directoryHint: .isDirectory)
    #expect(plan.bundle == bundle)
    #expect(
      plan.runCommand.executable
        == bundle?.appending(path: "Contents/MacOS/Harmony").path)
    #expect(plan.runCommand.arguments == ["--inspect"])
    #expect(plan.runCommand.inheritsTerminal)
    let dryRunLines = plan.dryRunDescription
      .split(separator: "\n", omittingEmptySubsequences: false)
      .map(String.init)
    #expect(dryRunLines.count == 3)
    #expect(dryRunLines[0] == plan.buildCommand.display)
    #expect(dryRunLines[1] == "# stage Harmony as \(plan.bundle.path)")
    #expect(dryRunLines[2] == plan.runCommand.invocation)
    #expect(SwiftPMDriver.usesApplicationRunBundle(for: request))

    var host = request
    host.destination = Destination(platform: .macOS)
    #expect(!SwiftPMDriver.usesApplicationRunBundle(for: host))
    host.runAsApplication = true
    #expect(SwiftPMDriver.usesApplicationRunBundle(for: host))
    host.destination = Destination(platform: .iOSSimulator)
    #expect(!SwiftPMDriver.usesApplicationRunBundle(for: host))
  }

  @Test func runBundleMetadataUsesThePackageInfoKlistUnlessTheRequestOverridesIt() throws {
    let root = FileManager.default.temporaryDirectory
      .appending(path: "kcode-run-metadata-\(UUID().uuidString)", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    try Data(
      """
      <?xml version="1.0" encoding="UTF-8"?>
      <klist version="1">
      <dict>
          <string key="BundleIdentifier">im.alight.harmony.catalyst</string>
          <string key="Version">4.2</string>
          <number key="BuildNumber">18</number>
      </dict>
      </klist>
      """.utf8
    ).write(to: root.appending(path: "Info.klist"))

    let metadata = try SwiftPMDriver.applicationBundleMetadata(for: BuildRequest(package: root))
    #expect(metadata.identifier == "im.alight.harmony.catalyst")
    #expect(metadata.version == "4.2")
    #expect(metadata.buildNumber == "18")

    var explicit = BuildRequest(package: root)
    explicit.applicationBundleIdentifier = "explicit.Harmony"
    explicit.applicationVersion = "9.0"
    explicit.applicationBuildNumber = "99"
    let overridden = try SwiftPMDriver.applicationBundleMetadata(for: explicit)
    #expect(overridden.identifier == "explicit.Harmony")
    #expect(overridden.version == "9.0")
    #expect(overridden.buildNumber == "99")
  }

  @Test func installCopiesTheExecutableAndWritesSceneApplicationMetadata() throws {
    let root = scratchRoot("kcode-catalyst-bundle")
    defer {
      do {
        try FileManager.default.removeItem(at: root)
      } catch {
        Issue.record("could not remove \(root.path): \(error)")
      }
    }
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let builtExecutable = root.appending(path: "Harmony")
    let executableContents = Data("mach-o placeholder".utf8)
    try executableContents.write(to: builtExecutable)
    let applications = root.appending(path: "Applications", directoryHint: .isDirectory)
    let description = MacCatalystRunBundle(
      executableName: "Harmony", destination: Destination(platform: .macCatalyst, osVersion: "27.1"))

    let bundle = try description.install(executable: builtExecutable, in: applications)

    #expect(bundle == applications.appending(path: "Harmony.app", directoryHint: .isDirectory))
    let copied = bundle.appending(path: "Contents/MacOS/Harmony")
    #expect(try Data(contentsOf: copied) == executableContents)
    let infoURL = bundle.appending(path: "Contents/Info.plist")
    var format = PropertyListSerialization.PropertyListFormat.xml
    let object = try PropertyListSerialization.propertyList(
      from: Data(contentsOf: infoURL), options: [], format: &format)
    let info = try #require(object as? [String: Any])
    #expect(info["CFBundleExecutable"] as? String == "Harmony")
    #expect(info["CFBundleIdentifier"] as? String == "kcode.harmony")
    #expect(info["CFBundleName"] as? String == "Harmony")
    #expect(info["CFBundlePackageType"] as? String == "APPL")
    #expect(info["LSMinimumSystemVersion"] as? String == "27.1")
    #expect(info["CFBundleSupportedPlatforms"] != nil)
    #expect(info["UIDeviceFamily"] != nil)
    #expect(info["UIApplicationSupportsIndirectInputEvents"] != nil)
    let scenes = try #require(info["UIApplicationSceneManifest"] as? [String: Any])
    #expect(scenes["UIApplicationSupportsMultipleScenes"] != nil)
  }

  @Test func installMergesTheInputApplicationsMetadata() throws {
    let root = scratchRoot("kcode-application-metadata")
    defer {
      do {
        try FileManager.default.removeItem(at: root)
      } catch {
        Issue.record("could not remove \(root.path): \(error)")
      }
    }
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let builtExecutable = root.appending(path: "Food Truck")
    try Data("mach-o placeholder".utf8).write(to: builtExecutable)
    let template = root.appending(path: "Info.plist")
    try Data(
      """
      <?xml version="1.0" encoding="UTF-8"?>
      <plist version="1.0"><dict><key>NSSupportsLiveActivities</key><true/></dict></plist>
      """.utf8
    ).write(to: template)
    let description = MacCatalystRunBundle(
      executableName: "Food Truck",
      destination: Destination(platform: .macOS, osVersion: "13.3"),
      infoPlistTemplate: template,
      bundleIdentifier: "com.example.apple-samplecode.Food-Truck",
      version: "2.1",
      buildNumber: "7")

    let bundle = try description.install(
      executable: builtExecutable,
      in: root.appending(path: "Applications", directoryHint: .isDirectory))

    let object = try PropertyListSerialization.propertyList(
      from: Data(contentsOf: bundle.appending(path: "Contents/Info.plist")), options: [], format: nil)
    let info = try #require(object as? [String: Any])
    #expect(info["NSSupportsLiveActivities"] as? Bool == true)
    #expect(info["CFBundleIdentifier"] as? String == "com.example.apple-samplecode.Food-Truck")
    #expect(info["CFBundleShortVersionString"] as? String == "2.1")
    #expect(info["CFBundleVersion"] as? String == "7")
    #expect(info["UIApplicationSceneManifest"] != nil)
  }

  @Test func installReplacesAPreviousBundleInsteadOfReusingIt() throws {
    let root = scratchRoot("kcode-catalyst-rebundle")
    defer {
      do {
        try FileManager.default.removeItem(at: root)
      } catch {
        Issue.record("could not remove \(root.path): \(error)")
      }
    }
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let builtExecutable = root.appending(path: "Probe")
    try Data("new executable".utf8).write(to: builtExecutable)
    let applications = root.appending(path: "Applications", directoryHint: .isDirectory)
    let description = MacCatalystRunBundle(
      executableName: "Probe", destination: Destination(platform: .macCatalyst))
    let bundle = try description.install(executable: builtExecutable, in: applications)
    try Data("stale".utf8).write(to: bundle.appending(path: "Contents/MacOS/stale-file"))

    try description.install(executable: builtExecutable, in: applications)

    #expect(!FileManager.default.fileExists(atPath: bundle.appending(path: "Contents/MacOS/stale-file").path))
    #expect(try Data(contentsOf: bundle.appending(path: "Contents/MacOS/Probe")) == Data("new executable".utf8))
  }

  @Test func installRefusesABundlePathBehindASymbolicLink() throws {
    let temporary = FileManager.default.temporaryDirectory
    guard try hasSymbolicLinkComponent(in: temporary) else { return }
    let applications = temporary
      .appending(path: "kcode-catalyst-refusal-\(UUID().uuidString)", directoryHint: .isDirectory)
    let description = MacCatalystRunBundle(
      executableName: "Harmony", destination: Destination(platform: .macCatalyst))

    #expect(throws: KCodeError.self) {
      try description.install(
        executable: temporary.appending(path: "missing-executable"),
        in: applications)
    }
    #expect(!FileManager.default.fileExists(atPath: applications.path))
  }

  @Test func runSelectionIsPathSafe() throws {
    var request = BuildRequest(package: FileManager.default.temporaryDirectory)
    request.destination = Destination(platform: .macCatalyst)
    request.target = "../Escape"
    let driver = SwiftPMDriver(console: .quiet)

    #expect(throws: KCodeError.self) {
      try driver.macCatalystRunPlan(for: request)
    }
  }

  @Test func exactInvocationKeepsPathsAndQuotesShellWords() {
    let command = Command(
      executable: "/tmp/space dir/Run'ner",
      arguments: ["plain", "two words", "it's"])

    #expect(
      command.invocation
        == "'/tmp/space dir/Run'\\''ner' plain 'two words' 'it'\\''s'")
  }
}
