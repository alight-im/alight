import Foundation

/// The two-step invocation a Mac Catalyst run needs: SwiftPM builds the
/// executable, then the copied executable starts from its application
/// bundle. `runCommand` is a direct process invocation rather than another
/// `swift run`, whose own child process would not carry the bundle path.
public struct MacCatalystRunPlan: Sendable, Equatable {
  /// The SwiftPM build invocation.
  public var buildCommand: Command
  /// The bundled executable invocation.
  public var runCommand: Command
  /// The executable product or target name.
  public var executableName: String
  /// The application bundle KCode assembles.
  public var bundle: URL

  /// Creates a run plan.
  public init(buildCommand: Command, runCommand: Command, executableName: String, bundle: URL) {
    self.buildCommand = buildCommand
    self.runCommand = runCommand
    self.executableName = executableName
    self.bundle = bundle
  }

  /// What `kcode run --dry-run` prints for this arrangement. The staging
  /// step is a comment because it is KCode file work rather than one shell
  /// command; the final line keeps the bundled executable's whole path,
  /// since the products-directory name is not on `PATH`.
  public var dryRunDescription: String {
    """
    \(buildCommand.display)
    # stage \(executableName) as \(bundle.path)
    \(runCommand.invocation)
    """
  }
}

/// The temporary application bundle a Mac Catalyst executable runs from.
/// UIKit's window system recognizes a Catalyst process as an application by
/// its bundle path and `Info.plist`; the executable itself remains the
/// SwiftPM build product, copied into the bundle rather than linked again.
struct MacCatalystRunBundle: Sendable, Equatable {
  /// The executable's file name and the bundle's base name.
  var executableName: String
  /// The destination the executable was built for.
  var destination: Destination?
  /// The input application's `Info.plist` template, when one exists.
  var infoPlistTemplate: URL?
  /// Bundle metadata recorded by the input application project.
  var bundleIdentifierOverride: String?
  var version: String?
  var buildNumber: String?

  /// Creates the bundle description for an executable and destination.
  init(
    executableName: String,
    destination: Destination?,
    infoPlistTemplate: URL? = nil,
    bundleIdentifier: String? = nil,
    version: String? = nil,
    buildNumber: String? = nil
  ) {
    self.executableName = executableName
    self.destination = destination
    self.infoPlistTemplate = infoPlistTemplate
    bundleIdentifierOverride = bundleIdentifier
    self.version = version
    self.buildNumber = buildNumber
  }

  /// The bundle directory inside `applicationsDirectory`.
  func bundleURL(in applicationsDirectory: URL) -> URL {
    applicationsDirectory.appending(path: "\(executableName).app", directoryHint: .isDirectory)
  }

  /// Where the executable runs inside `bundle`.
  func executableURL(in bundle: URL) -> URL {
    bundle.appending(path: "Contents/MacOS/\(executableName)")
  }

  /// Copies `executable` into a freshly assembled bundle in
  /// `applicationsDirectory` and returns the bundle. Replacing the whole
  /// bundle keeps a previous run's executable or property list from being
  /// reused after the target or destination changed.
  @discardableResult
  func install(executable: URL, in applicationsDirectory: URL) throws -> URL {
    let bundle = bundleURL(in: applicationsDirectory)
    try Self.requireNoSymbolicLinks(in: bundle)
    guard try !Self.isSymbolicLink(executable) else {
      throw KCodeError.invalidArgument("refusing to bundle the symbolic-link executable at \(executable.path)")
    }
    if FileManager.default.fileExists(atPath: bundle.path) {
      try FileManager.default.removeItem(at: bundle)
    }
    let contents = bundle.appending(path: "Contents", directoryHint: .isDirectory)
    let macOS = contents.appending(path: "MacOS", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: macOS, withIntermediateDirectories: true)
    try FileManager.default.copyItem(at: executable, to: macOS.appending(path: executableName))
    try infoPlistData().write(to: contents.appending(path: "Info.plist"))
    return bundle
  }

  /// Whether `url` itself is a symbolic link.
  static func isSymbolicLink(_ url: URL) throws -> Bool {
    let values = try url.resourceValues(forKeys: [.isSymbolicLinkKey])
    return values.isSymbolicLink ?? false
  }

  /// Fails before any bundle content is removed or written when `url` or an
  /// existing parent is a symbolic link. Missing trailing components are
  /// fine: they are the bundle directories this operation is about to create.
  static func requireNoSymbolicLinks(in url: URL) throws {
    var components: [URL] = []
    var component = url.standardizedFileURL
    // `pathComponents` is the finite depth of this platform's root spelling;
    // walking exactly that many parents avoids spelling the root ourselves.
    for _ in 0..<max(1, component.pathComponents.count) {
      components.append(component)
      component = component.deletingLastPathComponent()
    }
    for existing in components.reversed() {
      guard let values = try resourceValuesIfPresent(for: existing) else { return }
      if values.isSymbolicLink == true {
        throw KCodeError.invalidArgument("refusing to write through the symbolic link at \(existing.path)")
      }
    }
  }

  /// Resource values for an existing path, or nil when the path itself is
  /// absent. Unlike `fileExists`, this still sees a dangling symbolic link,
  /// so the replacement check cannot walk past one. Other lookup failures
  /// are thrown to the caller.
  static func resourceValuesIfPresent(for url: URL) throws -> URLResourceValues? {
    switch Result(catching: { try url.resourceValues(forKeys: [.isSymbolicLinkKey]) }) {
    case .success(let values):
      return values
    case .failure(let error):
      let cocoa = error as NSError
      if cocoa.domain == NSCocoaErrorDomain &&
        (cocoa.code == NSFileNoSuchFileError || cocoa.code == NSFileReadNoSuchFileError) {
        return nil
      }
      throw error
    }
  }

  /// The property list UIKit reads when deciding whether the process is a
  /// scene-capable application. An input project's plist supplies its own
  /// metadata; the executable and bundle keys are completed here, and the
  /// scene keys stay present on the native Mac destination too because the
  /// KiOS SwiftUI runtime uses the same scene model there.
  func infoPlistData() throws -> Data {
    let base = try Bundler.infoPlistData(
      name: executableName,
      identifier: bundleIdentifierOverride ?? bundleIdentifier,
      version: version ?? "1.0",
      buildNumber: buildNumber ?? "1",
      executable: executableName,
      destination: destination,
      template: infoPlistTemplate,
      identifierOverride: bundleIdentifierOverride)
    var format = PropertyListSerialization.PropertyListFormat.xml
    let object = try PropertyListSerialization.propertyList(from: base, options: [], format: &format)
    guard var dictionary = object as? [String: Any] else {
      throw KCodeError.invalidArgument("the assembled application Info.plist is not a dictionary")
    }
    if dictionary["CFBundleSupportedPlatforms"] == nil {
      dictionary["CFBundleSupportedPlatforms"] = ["MacOSX"]
    }
    if dictionary["LSMinimumSystemVersion"] == nil {
      dictionary["LSMinimumSystemVersion"] = destination?.osVersion ?? Platform.macCatalyst.defaultOSVersion
    }
    if dictionary["UIDeviceFamily"] == nil {
      dictionary["UIDeviceFamily"] = [2, 6]
    }
    if dictionary["UIApplicationSupportsIndirectInputEvents"] == nil {
      dictionary["UIApplicationSupportsIndirectInputEvents"] = true
    }
    var sceneManifest = dictionary["UIApplicationSceneManifest"] as? [String: Any] ?? [:]
    if sceneManifest["UIApplicationSupportsMultipleScenes"] == nil {
      sceneManifest["UIApplicationSupportsMultipleScenes"] = true
    }
    dictionary["UIApplicationSceneManifest"] = sceneManifest
    return try PropertyListSerialization.data(
      fromPropertyList: dictionary, format: .xml, options: 0)
  }

  /// A stable local-run bundle identifier. This is not a distribution
  /// identity; it only has to be well formed and unique enough for the
  /// executable being started.
  var bundleIdentifier: String {
    var characters = ""
    for character in executableName.lowercased() {
      if character.isASCII, character.isLetter || character.isNumber {
        characters.append(character)
      } else if character == "-" || character == "_" {
        characters.append("-")
      } else if character == "." {
        characters.append(character)
      }
    }
    let leaf = characters.isEmpty ? "executable" : characters
    return "kcode.\(leaf)"
  }

}
