/// The build engine SwiftPM uses. Nil on a build request means SwiftPM's
/// own default; naming one keeps the products layout and resumable
/// incremental behavior identical between the build and later queries.
public enum BuildSystem: String, Sendable, CaseIterable {
  /// SwiftPM's original build engine (`native` in SwiftPM 6.4; deprecated
  /// there, still the one whose interrupted builds keep finished work).
  case native
  /// Swift Build, SwiftPM 6.4's default engine.
  case swiftbuild
  /// Xcode build system integration (deprecated in SwiftPM 6.4).
  case xcode

  /// Parses SwiftPM's `--build-system` spellings; unknown names throw
  /// `KCodeError.invalidArgument`.
  public init(argument: String) throws {
    switch argument.lowercased() {
    case "native": self = .native
    case "swiftbuild": self = .swiftbuild
    case "xcode": self = .xcode
    default:
      throw KCodeError.invalidArgument(
        "unknown build system `\(argument)`; expected native, swiftbuild or xcode"
      )
    }
  }
}
