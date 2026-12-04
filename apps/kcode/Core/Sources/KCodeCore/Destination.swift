import Foundation

/// Where a build is headed, as an xcodebuild `-destination` specifier
/// describes it: `platform=…` plus optional `name=…`, `OS=…`, `arch=…`
/// and `id=…` keys, or `generic/platform=…`.
public struct Destination: Sendable, Equatable {
  /// The target platform.
  public var platform: Platform
  /// The OS version from `OS=…`, or the platform's default when omitted or
  /// `latest`.
  public var osVersion: String
  /// `name=…` (a device or simulator name), when given.
  public var name: String?
  /// `id=…` (a device UDID), when given.
  public var id: String?
  /// `arch=…`, when given.
  public var arch: String?
  /// Whether the specifier was `generic/…` (any matching device rather
  /// than a specific one).
  public var generic: Bool

  /// Creates a destination for `platform` on its default OS version.
  public init(platform: Platform, osVersion: String? = nil) {
    self.platform = platform
    self.osVersion = osVersion ?? platform.defaultOSVersion
    name = nil
    id = nil
    arch = nil
    generic = false
  }

  /// Parses an xcodebuild `-destination` value.
  ///
  /// Accepted forms: `platform=macOS`,
  /// `platform=iOS Simulator,name=iPhone 17,OS=26.2`,
  /// `generic/platform=iOS`, `platform=macOS,variant=Mac Catalyst`. A
  /// `variant` other than the platform's own name or Mac Catalyst is an
  /// error: building for the wrong variant silently would produce a
  /// binary for a different platform than the one asked for. Unknown keys are kept out of the result but do
  /// not fail parsing; a specifier without `platform=` is an error.
  public init(specifier: String) throws {
    var specifier = specifier.trimmingCharacters(in: .whitespaces)
    generic = false
    if specifier.hasPrefix("generic/") {
      generic = true
      specifier.removeFirst("generic/".count)
    }
    var keys: [String: String] = [:]
    for pair in specifier.components(separatedBy: ",") {
      let parts = pair.components(separatedBy: "=")
      guard parts.count == 2 else {
        throw KCodeError.invalidArgument("malformed destination `\(specifier)`")
      }
      keys[parts[0].trimmingCharacters(in: .whitespaces).lowercased()] =
        parts[1].trimmingCharacters(in: .whitespaces)
    }
    guard let platformName = keys["platform"] else {
      throw KCodeError.invalidArgument(
        "destination `\(specifier)` has no platform; expected `platform=…`"
      )
    }
    let named = try Platform(argument: platformName)
    if let variant = keys["variant"], variant.lowercased() != named.rawValue.lowercased() {
      guard named == .macOS, try Platform(argument: variant) == .macCatalyst else {
        throw KCodeError.invalidArgument(
          "destination `\(specifier)` names variant `\(variant)`, which `\(named.rawValue)` does not have"
        )
      }
      platform = .macCatalyst
    } else {
      platform = named
    }
    if let os = keys["os"], os != "latest" {
      osVersion = os
    } else {
      osVersion = platform.defaultOSVersion
    }
    let versionComponents = osVersion.split(separator: ".", omittingEmptySubsequences: false)
    if versionComponents.isEmpty || versionComponents.contains(where: { component in
      component.isEmpty || component.contains(where: { !$0.isASCII || !$0.isNumber })
    }) {
      throw KCodeError.invalidArgument(
        "destination `\(specifier)` names malformed OS version `\(osVersion)`"
      )
    }
    name = keys["name"]
    id = keys["id"]
    arch = keys["arch"]
    if let arch,
       arch.isEmpty || arch.contains(where: { character in
         !character.isASCII || !(character.isLetter || character.isNumber || character == "_")
       }) {
      throw KCodeError.invalidArgument(
        "destination `\(specifier)` names malformed arch `\(arch)`"
      )
    }
  }

  /// The Swift target triple this destination builds for, or nil for a
  /// host macOS build whose architecture is not named.
  public var targetTriple: String? {
    platform.triple(osVersion: osVersion, architecture: arch)
  }

  /// SwiftPM arguments that make the whole build plan for this destination.
  /// SwiftPM's `--triple` decides the products directory, platform conditions
  /// in manifests and the SDK layout; passing the triple only to `swiftc`
  /// would leave those decisions on the host. The host platform (`macOS`
  /// with no explicit arch) adds nothing.
  public var swiftPMFlags: [String] {
    guard let triple = targetTriple else { return [] }
    return ["--triple", triple]
  }

  /// Compiler and linker flags every iOS-family build needs, independent of
  /// how the destination was spelled: cross-import overlays are part of the
  /// platform's module shape, and its products link the C++ runtime.
  public var iOSFamilySwiftPMFlags: [String] {
    guard platform.isIOSFamily else { return [] }
    return [
      "-Xswiftc", "-Xfrontend", "-Xswiftc", "-enable-cross-import-overlays",
      "-Xlinker", "-lc++",
    ]
  }

  /// Compiler flags SwiftPM's native build engine needs for a versioned
  /// macOS destination. Swift Build plans every compile for `--triple`'s OS
  /// version; the native engine still plans a package at its own deployment
  /// target, so a macOS triple is passed to the compiler as well. iOS-family
  /// triples are excluded because their cross builds also compile host tools,
  /// which must keep the host target.
  public var nativeBuildSystemSwiftPMFlags: [String] {
    guard let triple = targetTriple,
          triple.contains("-apple-macosx")
    else { return [] }
    return ["-Xswiftc", "-target", "-Xswiftc", triple]
  }
}
