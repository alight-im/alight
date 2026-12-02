/// Debug or release. Named and spelled like the xcodebuild `-configuration`
/// values so compatibility mode maps them one-to-one.
public enum BuildConfiguration: String, Sendable, CaseIterable {
  case debug = "Debug"
  case release = "Release"

  /// Parses a configuration name case-insensitively; unknown names throw
  /// `KCodeError.invalidArgument`.
  public init(argument: String) throws {
    switch argument.lowercased() {
    case "debug": self = .debug
    case "release": self = .release
    default:
      throw KCodeError.invalidArgument(
        "unknown configuration `\(argument)`; expected Debug or Release"
      )
    }
  }

  /// The `swift build -c` value.
  public var swiftPMValue: String { rawValue.lowercased() }
}
