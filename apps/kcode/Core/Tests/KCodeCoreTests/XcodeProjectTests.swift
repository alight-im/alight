import Foundation
import Testing
@testable import KCodeCore

@Suite("Xcode project ingestion")
struct XcodeProjectTests {
  @Test func readsTargetMembershipAndSynthesizesAPackageOutsideTheCheckout() throws {
    let root = FileManager.default.temporaryDirectory
      .appending(path: "kcode-xcodeproj-\(UUID().uuidString)", directoryHint: .isDirectory)
    let checkout = root.appending(path: "Checkout", directoryHint: .isDirectory)
    let project = checkout.appending(path: "Sample.xcodeproj", directoryHint: .isDirectory)
    let app = checkout.appending(path: "App", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
    try Data("@main struct App {}\n".utf8).write(to: app.appending(path: "main.swift"))
    try Data("struct IOSOnlyFeature {}\n".utf8).write(to: app.appending(path: "IOSOnlyFeature.swift"))
    try FileManager.default.createDirectory(
      at: app.appending(path: "Assets.xcassets", directoryHint: .isDirectory), withIntermediateDirectories: true)
    try Data("{}\n".utf8).write(to: app.appending(path: "Assets.xcassets/Contents.json"))
    let storeKitDirectory = app.appending(path: "Store", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: storeKitDirectory, withIntermediateDirectories: true)
    try Data("{}\n".utf8).write(to: storeKitDirectory.appending(path: "Products.storekit"))
    try FileManager.default.createDirectory(
      at: app.appending(path: "en.lproj", directoryHint: .isDirectory), withIntermediateDirectories: true)
    try Data("\"title\" = \"Title\";\n".utf8).write(to: app.appending(path: "en.lproj/Localizable.strings"))
    try Data(
      """
      <?xml version="1.0" encoding="UTF-8"?>
      <plist version="1.0"><dict><key>NSSupportsLiveActivities</key><true/></dict></plist>
      """.utf8
    ).write(to: app.appending(path: "Info.plist"))

    let objects: [String: Any] = [
      "rootGroup": ["isa": "PBXGroup", "children": ["appGroup"], "sourceTree": "<group>"],
      "appGroup": ["isa": "PBXGroup", "children": ["mainFile", "iosFile", "assetFile", "storeFile", "localizedGroup"], "path": "App", "sourceTree": "<group>"],
      "mainFile": ["isa": "PBXFileReference", "path": "main.swift", "sourceTree": "<group>"],
      "iosFile": ["isa": "PBXFileReference", "path": "IOSOnlyFeature.swift", "sourceTree": "<group>"],
      "assetFile": ["isa": "PBXFileReference", "path": "Assets.xcassets", "sourceTree": "<group>"],
      "storeFile": ["isa": "PBXFileReference", "path": "Store/Products.storekit", "sourceTree": "<group>"],
      "localizedGroup": ["isa": "PBXVariantGroup", "children": ["englishStrings"], "name": "Localizable.strings", "sourceTree": "<group>"],
      "englishStrings": ["isa": "PBXFileReference", "path": "en.lproj/Localizable.strings", "sourceTree": "<group>"],
      "mainBuild": ["isa": "PBXBuildFile", "fileRef": "mainFile"],
      "iosBuild": ["isa": "PBXBuildFile", "fileRef": "iosFile", "platformFilters": ["ios"]],
      "assetBuild": ["isa": "PBXBuildFile", "fileRef": "assetFile"],
      "stringsBuild": ["isa": "PBXBuildFile", "fileRef": "localizedGroup"],
      "sources": ["isa": "PBXSourcesBuildPhase", "files": ["mainBuild", "iosBuild"]],
      "resources": ["isa": "PBXResourcesBuildPhase", "files": ["assetBuild", "stringsBuild"]],
      "debug": [
        "isa": "XCBuildConfiguration",
        "name": "Debug",
        "buildSettings": [
          "PRODUCT_NAME": "$(TARGET_NAME)",
          "SWIFT_ACTIVE_COMPILATION_CONDITIONS": "DEBUG EXTRA_FEATURE",
          "MACOSX_DEPLOYMENT_TARGET": "13.3",
          "IPHONEOS_DEPLOYMENT_TARGET": "16.4",
          "MACCATALYST_DEPLOYMENT_TARGET": "16.4",
          "SUPPORTS_MACCATALYST": "YES",
          "INFOPLIST_FILE": "App/Info.plist",
          "GENERATE_INFOPLIST_FILE": "YES",
          "INFOPLIST_KEY_CFBundleDisplayName": "My App",
          "INFOPLIST_KEY_LSApplicationCategoryType": "public.app-category.food-and-drink",
          "INFOPLIST_KEY_UIApplicationSceneManifest_Generation": "YES",
          "INFOPLIST_KEY_UIApplicationSupportsIndirectInputEvents": "YES",
          "INFOPLIST_KEY_UILaunchScreen_Generation": "YES",
          "INFOPLIST_KEY_UISupportedInterfaceOrientations": "UIInterfaceOrientationPortrait",
          "INFOPLIST_KEY_UISupportedInterfaceOrientations_iPad": "UIInterfaceOrientationLandscapeLeft UIInterfaceOrientationLandscapeRight",
          "ASSETCATALOG_COMPILER_APPICON_NAME": "AppIcon",
          "ASSETCATALOG_COMPILER_GLOBAL_ACCENT_COLOR_NAME": "AccentColor",
          "PRODUCT_BUNDLE_IDENTIFIER": "com.example.${DISAMBIGUATOR}My-App",
          "MARKETING_VERSION": "2.1",
          "CURRENT_PROJECT_VERSION": "7",
        ],
      ],
      "configurations": ["isa": "XCConfigurationList", "buildConfigurations": ["debug"]],
      "target": [
        "isa": "PBXNativeTarget",
        "name": "My App",
        "productName": "My App",
        "productType": "com.apple.product-type.application",
        "buildPhases": ["sources", "resources"],
        "buildConfigurationList": "configurations",
        "packageProductDependencies": [],
      ],
    ]
    let data = try PropertyListSerialization.data(
      fromPropertyList: ["objects": objects], format: .xml, options: 0)
    try data.write(to: project.appending(path: "project.pbxproj"))

    let parsed = try XcodeProject(url: project)
    let target = try #require(parsed.target(named: "My App"))
    #expect(target.moduleName == "MyApp")
    #expect(target.sources == ["App/main.swift", "App/IOSOnlyFeature.swift"])
    #expect(target.sourceFiles.last?.platformFilters == ["ios"])
    #expect(target.resources == ["App/Assets.xcassets", "App/en.lproj/Localizable.strings"])
    #expect(target.compilationConditions == ["EXTRA_FEATURE"])
    #expect(target.infoPlist == "App/Info.plist")
    #expect(target.generatesInfoPlist)
    #expect(target.infoPlistSettings["INFOPLIST_KEY_CFBundleDisplayName"] == "My App")
    #expect(target.appIconName == "AppIcon")
    #expect(target.accentColorName == "AccentColor")
    #expect(target.bundleIdentifier == "com.example.My-App")
    #expect(target.version == "2.1")
    #expect(target.buildNumber == "7")
    #expect(parsed.storeKitConfigurations == ["App/Store/Products.storekit"])
    #expect(target.macCatalystDeploymentTarget == "16.4")
    #expect(target.supportsMacCatalyst)

    let treeRoot = root.appending(path: "kios", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(
      at: treeRoot.appending(path: "KExample", directoryHint: .isDirectory), withIntermediateDirectories: true)
    try Data("// swift-tools-version: 6.4\nimport PackageDescription\nlet package = Package(name: \"KExample\")\n".utf8)
      .write(to: treeRoot.appending(path: "KExample/Package.swift"))
    let tree = try #require(KiosTree(at: treeRoot))

    let store = DerivedDataStore(root: root.appending(path: "Derived", directoryHint: .isDirectory))
    let package = try parsed.synthesizePackage(in: store, kiosTreePath: tree.url.path)
    #expect(package.standardizedFileURL.path.hasPrefix(store.root.standardizedFileURL.path))
    let generatedConfig = try ProjectConfig.load(for: package)
    #expect(generatedConfig?.kiosTree == treeRoot.path)
    #expect(FileManager.default.fileExists(atPath: package.appending(path: "Sources/MyApp/App/main.swift").path))
    #expect(!FileManager.default.fileExists(atPath: package.appending(path: "Sources/MyApp/App/IOSOnlyFeature.swift").path))
    let iosPackage = try parsed.synthesizePackage(in: store, platform: .iOS)
    #expect(iosPackage != package)
    #expect(FileManager.default.fileExists(atPath: iosPackage.appending(path: "Sources/MyApp/App/IOSOnlyFeature.swift").path))
    #expect(FileManager.default.fileExists(
      atPath: package.appending(path: "ApplicationResources/MyApp/Assets.xcassets/Contents.json").path))
    #expect(FileManager.default.fileExists(
      atPath: package.appending(path: "ApplicationResources/MyApp/en.lproj/Localizable.strings").path))
    #expect(!FileManager.default.fileExists(
      atPath: package.appending(path: "Sources/MyApp/Resources/Assets.xcassets/Contents.json").path))
    #expect(FileManager.default.fileExists(atPath: package.appending(path: "ApplicationInfo/MyApp.plist").path))
    #expect(FileManager.default.fileExists(
      atPath: package.appending(path: "StoreKitConfiguration/App/Store/Products.storekit").path))
    #expect(!FileManager.default.fileExists(
      atPath: package.appending(path: "ApplicationResources/MyApp/Products.storekit").path))
    let applicationInfoObject = try PropertyListSerialization.propertyList(
      from: Data(contentsOf: package.appending(path: "ApplicationInfo/MyApp.plist")),
      format: nil)
    let applicationInfo = try #require(applicationInfoObject as? [String: Any])
    #expect(applicationInfo["NSSupportsLiveActivities"] as? Bool == true)
    #expect(applicationInfo["CFBundleDisplayName"] as? String == "My App")
    #expect(applicationInfo["LSMinimumSystemVersion"] as? String == "13.3")
    #expect(applicationInfo["LSApplicationCategoryType"] as? String == "public.app-category.food-and-drink")
    #expect(applicationInfo["UIApplicationSupportsIndirectInputEvents"] as? Bool == true)
    #expect(applicationInfo["UILaunchScreen"] as? [String: Any] != nil)
    #expect(applicationInfo["UISupportedInterfaceOrientations"] as? [String] == ["UIInterfaceOrientationPortrait"])
    #expect(applicationInfo["UISupportedInterfaceOrientations~ipad"] as? [String] == [
      "UIInterfaceOrientationLandscapeLeft",
      "UIInterfaceOrientationLandscapeRight",
    ])
    let sceneManifest = try #require(applicationInfo["UIApplicationSceneManifest"] as? [String: Any])
    #expect(sceneManifest["UIApplicationSupportsMultipleScenes"] as? Bool == true)
    let manifest = try String(contentsOf: package.appending(path: "Package.swift"), encoding: .utf8)
    #expect(manifest.contains("platforms: [.macOS(\"13.3\"), .iOS(\"16.4\"), .macCatalyst(\"16.4\")],"))
    #expect(manifest.contains(".executable(name: \"My App\", targets: [\"MyApp\"])"))
    #expect(manifest.contains(".define(\"EXTRA_FEATURE\")"))
    #expect(!manifest.contains(".process(\"Resources\")"))
    #expect(!FileManager.default.fileExists(atPath: checkout.appending(path: "Package.swift").path))
  }

  @Test func baseConfigurationVariablesExpandThroughTargetBuildSettings() throws {
    let root = FileManager.default.temporaryDirectory
      .appending(path: "kcode-xcodeproj-xcconfig-\(UUID().uuidString)", directoryHint: .isDirectory)
    let checkout = root.appending(path: "Checkout", directoryHint: .isDirectory)
    let project = checkout.appending(path: "Sample.xcodeproj", directoryHint: .isDirectory)
    let configuration = checkout.appending(path: "Configuration", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: configuration, withIntermediateDirectories: true)
    // Food Truck's sample configuration uses this same indirection: its bundle
    // identifier names SAMPLE_CODE_DISAMBIGUATOR, which the shared xcconfig
    // defines as the target's DEVELOPMENT_TEAM build setting.
    try Data("DISAMBIGUATOR = ${TEAM_TOKEN} // one per signing team\nEXTRA_CONDITIONS = EXTRA_FEATURE\nSWIFT_ACTIVE_COMPILATION_CONDITIONS = BASE_FEATURE\n".utf8)
      .write(to: configuration.appending(path: "Sample.xcconfig"))

    let objects: [String: Any] = [
      "rootGroup": ["isa": "PBXGroup", "children": ["configurationGroup"], "sourceTree": "<group>"],
      "configurationGroup": ["isa": "PBXGroup", "children": ["configFile"], "path": "Configuration", "sourceTree": "<group>"],
      "configFile": ["isa": "PBXFileReference", "path": "Sample.xcconfig", "sourceTree": "<group>"],
      "debug": [
        "isa": "XCBuildConfiguration",
        "name": "Debug",
        "baseConfigurationReference": "configFile",
        "buildSettings": [
          "TEAM_TOKEN": "signed-",
          "PRODUCT_NAME": "$(TARGET_NAME)",
          "PRODUCT_BUNDLE_IDENTIFIER": "com.example.${DISAMBIGUATOR}My-App",
          "SWIFT_ACTIVE_COMPILATION_CONDITIONS": "DEBUG $(inherited) ${EXTRA_CONDITIONS}",
        ],
      ],
      "configurations": ["isa": "XCConfigurationList", "buildConfigurations": ["debug"]],
      "target": [
        "isa": "PBXNativeTarget",
        "name": "My App",
        "productName": "My App",
        "productType": "com.apple.product-type.application",
        "buildPhases": [],
        "buildConfigurationList": "configurations",
        "packageProductDependencies": [],
      ],
    ]
    let data = try PropertyListSerialization.data(
      fromPropertyList: ["objects": objects], format: .xml, options: 0)
    try data.write(to: project.appending(path: "project.pbxproj"))

    let parsed = try XcodeProject(url: project)
    let target = try #require(parsed.target(named: "My App"))
    #expect(target.bundleIdentifier == "com.example.signed-My-App")
    #expect(target.compilationConditions == ["BASE_FEATURE", "EXTRA_FEATURE"])
  }

  @Test func projectSettingsAndXCConfigIncludesFlowIntoTargetBuildSettings() throws {
    let root = FileManager.default.temporaryDirectory
      .appending(path: "kcode-xcodeproj-project-settings-\(UUID().uuidString)", directoryHint: .isDirectory)
    let checkout = root.appending(path: "Checkout", directoryHint: .isDirectory)
    let project = checkout.appending(path: "Sample.xcodeproj", directoryHint: .isDirectory)
    let configuration = checkout.appending(path: "Configuration", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: configuration, withIntermediateDirectories: true)
    try Data("ORDER_CONDITION = included\n".utf8)
      .write(to: configuration.appending(path: "Ordering.xcconfig"))
    try Data(
      """
      #include "Ordering.xcconfig"
      #include? "Missing.xcconfig"
      ORDER_CONDITION = shared
      SHARED_CONDITION = $(ORDER_CONDITION)_PROJECT_FEATURE
      INCLUDED_TEAM = included-
      """.utf8
    ).write(to: configuration.appending(path: "Shared.xcconfig"))

    let objects: [String: Any] = [
      "rootGroup": ["isa": "PBXGroup", "children": ["configurationGroup"], "sourceTree": "<group>"],
      "configurationGroup": ["isa": "PBXGroup", "children": ["configFile"], "path": "Configuration", "sourceTree": "<group>"],
      "configFile": ["isa": "PBXFileReference", "path": "Shared.xcconfig", "sourceTree": "<group>"],
      "projectDebug": [
        "isa": "XCBuildConfiguration",
        "name": "Debug",
        "baseConfigurationReference": "configFile",
        "buildSettings": [
          "SWIFT_ACTIVE_COMPILATION_CONDITIONS": "$(SHARED_CONDITION)",
          "PRODUCT_BUNDLE_IDENTIFIER": "com.example.${INCLUDED_TEAM}app",
          "CURRENT_PROJECT_VERSION": "9",
        ],
      ],
      "projectConfigurations": ["isa": "XCConfigurationList", "buildConfigurations": ["projectDebug"]],
      "project": [
        "isa": "PBXProject",
        "targets": ["target"],
        "buildConfigurationList": "projectConfigurations",
      ],
      "targetDebug": [
        "isa": "XCBuildConfiguration",
        "name": "Debug",
        "buildSettings": [
          "PRODUCT_NAME": "$(TARGET_NAME)",
          "SWIFT_ACTIVE_COMPILATION_CONDITIONS": "DEBUG $(inherited) TARGET_FEATURE",
        ],
      ],
      "targetConfigurations": ["isa": "XCConfigurationList", "buildConfigurations": ["targetDebug"]],
      "target": [
        "isa": "PBXNativeTarget",
        "name": "My App",
        "productName": "My App",
        "productType": "com.apple.product-type.application",
        "buildPhases": [],
        "buildConfigurationList": "targetConfigurations",
        "packageProductDependencies": [],
      ],
    ]
    let data = try PropertyListSerialization.data(
      fromPropertyList: ["objects": objects], format: .xml, options: 0)
    try data.write(to: project.appending(path: "project.pbxproj"))

    let parsed = try XcodeProject(url: project)
    let target = try #require(parsed.target(named: "My App"))
    #expect(target.compilationConditions == ["shared_PROJECT_FEATURE", "TARGET_FEATURE"])
    #expect(target.bundleIdentifier == "com.example.included-app")
    #expect(target.buildNumber == "9")
  }

  @Test func applicationTargetsKeepProjectOrderRatherThanObjectIdentifierOrder() throws {
    let root = FileManager.default.temporaryDirectory
      .appending(path: "kcode-xcodeproj-order-\(UUID().uuidString)", directoryHint: .isDirectory)
    let project = root.appending(path: "Sample.xcodeproj", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)

    func applicationTarget(_ name: String) -> [String: Any] {
      [
        "isa": "PBXNativeTarget",
        "name": name,
        "productName": name,
        "productType": "com.apple.product-type.application",
        "buildPhases": [],
        "packageProductDependencies": [],
      ]
    }
    let objects: [String: Any] = [
      "project": [
        "isa": "PBXProject",
        // Xcode orders the simple application first. The opaque identifiers sort
        // in the opposite order, which is the regression this test pins down.
        "targets": ["zSimpleApplication", "aExtendedApplication"],
      ],
      "zSimpleApplication": applicationTarget("Simple Application"),
      "aExtendedApplication": applicationTarget("Extended Application"),
    ]
    let data = try PropertyListSerialization.data(
      fromPropertyList: ["objects": objects], format: .xml, options: 0)
    try data.write(to: project.appending(path: "project.pbxproj"))

    let parsed = try XcodeProject(url: project)
    #expect(parsed.targets.map(\.name) == ["Simple Application", "Extended Application"])
  }
}
