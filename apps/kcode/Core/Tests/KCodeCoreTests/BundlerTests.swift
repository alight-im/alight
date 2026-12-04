import Foundation
import Testing
@testable import KCodeCore

@Suite("application bundle assembly")
struct BundlerTests {
  @Test func catalystInfoPlistDescribesASceneApplication() throws {
    let destination = Destination(platform: .macCatalyst)
    let data = try Bundler.infoPlistData(
      name: "Harmony",
      identifier: "im.alight.harmony",
      version: "1.0",
      buildNumber: "1",
      executable: "Harmony",
      destination: destination,
      template: nil)

    let object = try PropertyListSerialization.propertyList(from: data, options: [], format: nil)
    let plist = try #require(object as? [String: Any])
    #expect(plist["CFBundleExecutable"] as? String == "Harmony")
    #expect(plist["CFBundleIdentifier"] as? String == "im.alight.harmony")
    #expect(plist["CFBundlePackageType"] as? String == "APPL")
    #expect(plist["UIDeviceFamily"] != nil)
    #expect(plist["UIApplicationSupportsIndirectInputEvents"] as? Bool == true)
    let scenes = try #require(plist["UIApplicationSceneManifest"] as? [String: Any])
    #expect(scenes["UIApplicationSupportsMultipleScenes"] as? Bool == true)
    #expect(plist["LSMinimumSystemVersion"] as? String == destination.osVersion)
  }

  @Test func packageInfoPlistIsAVariableExpandedTemplate() throws {
    let root = FileManager.default.temporaryDirectory
      .appending(path: "kcode-bundler-template-\(UUID().uuidString)", directoryHint: .isDirectory)
    defer {
      do {
        try FileManager.default.removeItem(at: root)
      } catch {
        Issue.record("could not remove \(root.path): \(error)")
      }
    }
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let template = root.appending(path: "Info.plist")
    try Data(
      """
      <?xml version="1.0" encoding="UTF-8"?>
      <plist version="1.0">
      <dict>
        <key>CFBundleExecutable</key>
        <string>$(EXECUTABLE_NAME)</string>
        <key>CFBundleIdentifier</key>
        <string>com.example.hardcoded</string>
        <key>CFBundleName</key>
        <string>$(PRODUCT_NAME)</string>
        <key>NSCameraUsageDescription</key>
        <string>Needed for attachments.</string>
      </dict>
      </plist>
      """.utf8
    ).write(to: template)

    let data = try Bundler.infoPlistData(
      name: "Harmony",
      identifier: "kcode.Harmony",
      version: "2.0",
      buildNumber: "42",
      executable: "Harmony",
      destination: Destination(platform: .macCatalyst),
      template: template)
    let object = try PropertyListSerialization.propertyList(from: data, options: [], format: nil)
    let plist = try #require(object as? [String: Any])

    #expect(plist["CFBundleExecutable"] as? String == "Harmony")
    #expect(plist["CFBundleIdentifier"] as? String == "com.example.hardcoded")
    #expect(plist["CFBundleName"] as? String == "Harmony")
    #expect(plist["NSCameraUsageDescription"] as? String == "Needed for attachments.")
    #expect(plist["UIApplicationSceneManifest"] != nil)

    let explicit = try Bundler.infoPlistData(
      name: "Harmony",
      identifier: "com.example.commandline",
      version: "2.0",
      buildNumber: "42",
      executable: "Harmony",
      destination: Destination(platform: .macCatalyst),
      template: template,
      identifierOverride: "com.example.commandline")
    let explicitObject = try PropertyListSerialization.propertyList(
      from: explicit, options: [], format: nil)
    let explicitPlist = try #require(explicitObject as? [String: Any])
    #expect(explicitPlist["CFBundleIdentifier"] as? String == "com.example.commandline")
  }

  @Test func packageInfoKlistSuppliesTheBundleIdentity() throws {
    let root = FileManager.default.temporaryDirectory
      .appending(path: "kcode-bundler-klist-\(UUID().uuidString)", directoryHint: .isDirectory)
    defer {
      do {
        try FileManager.default.removeItem(at: root)
      } catch {
        Issue.record("could not remove \(root.path): \(error)")
      }
    }
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    try Data(
      """
      <?xml version="1.0" encoding="UTF-8"?>
      <klist version="1">
      <dict>
          <string key="BundleIdentifier">app.Harmony</string>
          <string key="DisplayName">Harmony</string>
          <string key="Version">3.1</string>
          <number key="BuildNumber">1</number>
          <string key="Executable">Harmony</string>
          <string key="PackageType">APPL</string>
      </dict>
      </klist>
      """.utf8
    ).write(to: root.appending(path: "Info.klist"))

    let loaded = try Bundler.infoKlistMetadata(in: root)
    let metadata = try #require(loaded)
    #expect(metadata.identifier == "app.Harmony")
    #expect(metadata.version == "3.1")
    #expect(metadata.buildNumber == "1")
  }

}
